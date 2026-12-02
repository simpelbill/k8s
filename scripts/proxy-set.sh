#!/bin/bash
# 在 master 或 worker 上写入同一套代理，并让当前登录会话直接可用。

PROXY_URL="http://192.168.100.1:7897"
NO_PROXY_LIST="localhost,127.0.0.1,192.168.100.0/24,10.244.0.0/16,10.96.0.0/12,.svc,.cluster.local"
DROPIN_DIR="/etc/systemd/system/containerd.service.d"
DROPIN_FILE="${DROPIN_DIR}/http-proxy.conf"
APT_PROXY_FILE="/etc/apt/apt.conf.d/95proxy"
BASHRC="${HOME}/.bashrc"

sourced=0
if [[ "${BASH_SOURCE[0]-}" != "$0" ]]; then
  sourced=1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROXY_FILE="${SCRIPT_DIR}/proxy.sh"

# 脚本在子进程里 export 影响不到当前登录会话。把命令送进当前终端，
# 脚本退出后由这个会话自己执行。
feed_current_shell() {
  local line=$1
  perl - "$line" <<'PERL'
use strict;
my $line = ($ARGV[0] // "") . "\n";
open(my $tty, "+<", "/dev/tty") or die "无法打开当前终端: $!";
for (my $i = 0; $i < length($line); $i++) {
  my $ch = substr($line, $i, 1);
  ioctl($tty, 0x5412, $ch) or die "无法把命令送进当前会话: $!";
}
PERL
}

# 新登录读 ~/.bashrc。这里只挂同目录的 proxy.sh，不另写一份固定路径。
install_login_hook() {
  touch "${BASHRC}"
  local tmp
  tmp="$(mktemp)"
  awk '
    /^# proxy-dir begin$/ { skip=1; next }
    /^# proxy-dir end$/ { skip=0; next }
    skip { next }
    { print }
  ' "${BASHRC}" > "${tmp}"
  {
    cat "${tmp}"
    printf '%s\n. %s\n%s\n' "# proxy-dir begin" "${PROXY_FILE}" "# proxy-dir end"
  } > "${BASHRC}"
  rm -f "${tmp}"
}

main() {
  if [[ "$(id -u)" -ne 0 ]]; then
    echo "代理设置失败: 请用 root 执行"
    return 1
  fi

  if ! command -v curl >/dev/null 2>&1; then
    echo "代理设置失败: 未找到 curl"
    return 1
  fi

  if ! systemctl cat containerd >/dev/null 2>&1; then
    echo "代理设置失败: 未找到 containerd 服务"
    return 1
  fi

  if ! cat > "${PROXY_FILE}" << EOF
export http_proxy=${PROXY_URL}
export https_proxy=${PROXY_URL}
export HTTP_PROXY=${PROXY_URL}
export HTTPS_PROXY=${PROXY_URL}
export no_proxy=${NO_PROXY_LIST}
export NO_PROXY="\${no_proxy}"
EOF
  then
    echo "代理设置失败: 无法写入 ${PROXY_FILE}"
    return 1
  fi
  chmod 644 "${PROXY_FILE}"

  if ! install_login_hook; then
    echo "代理设置失败: 无法把同目录 proxy.sh 挂到 ${BASHRC}"
    return 1
  fi

  mkdir -p "${DROPIN_DIR}"
  if ! cat > "${DROPIN_FILE}" << EOF
[Service]
Environment="HTTP_PROXY=${PROXY_URL}"
Environment="HTTPS_PROXY=${PROXY_URL}"
Environment="NO_PROXY=${NO_PROXY_LIST}"
EOF
  then
    echo "代理设置失败: 无法写入 ${DROPIN_FILE}"
    return 1
  fi
  chmod 644 "${DROPIN_FILE}"

  install -d /etc/apt/apt.conf.d
  if ! cat > "${APT_PROXY_FILE}" << EOF
Acquire::http::Proxy "${PROXY_URL}";
Acquire::https::Proxy "${PROXY_URL}";
EOF
  then
    echo "代理设置失败: 无法写入 ${APT_PROXY_FILE}"
    return 1
  fi
  chmod 644 "${APT_PROXY_FILE}"

  if ! grep -q "Acquire::https::Proxy \"${PROXY_URL}\";" "${APT_PROXY_FILE}"; then
    echo "代理设置失败: apt 未写入 HTTPS 代理"
    return 1
  fi

  if ! systemctl daemon-reload; then
    echo "代理设置失败: systemctl daemon-reload 失败"
    return 1
  fi

  if ! systemctl restart containerd; then
    echo "代理设置失败: containerd 重启失败"
    return 1
  fi

  if ! systemctl is-active --quiet containerd; then
    echo "代理设置失败: containerd 未处于 active"
    return 1
  fi

  local env_line profile_proxy curl_err http_code
  env_line="$(systemctl show containerd --property=Environment --no-pager)"
  if [[ "${env_line}" != *"HTTP_PROXY=${PROXY_URL}"* ]]; then
    echo "代理设置失败: containerd 未加载 HTTP_PROXY"
    echo "${env_line}"
    return 1
  fi

  profile_proxy="$(PROXY_FILE="${PROXY_FILE}" bash -c 'source "$PROXY_FILE" && printf %s "$https_proxy"')"
  if [[ "${profile_proxy}" != "${PROXY_URL}" ]]; then
    echo "代理设置失败: ${PROXY_FILE} 未正确导出 https_proxy"
    return 1
  fi

  curl_err="$(mktemp)"
  http_code="$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 8 --max-time 20 --proxy "${PROXY_URL}" https://www.google.com 2>"${curl_err}")" || true
  if [[ ! "${http_code}" =~ ^[23][0-9][0-9]$ ]]; then
    echo "代理设置失败: 经 ${PROXY_URL} 访问 https://www.google.com 未成功 (HTTP ${http_code:-无})"
    if [[ -s "${curl_err}" ]]; then
      cat "${curl_err}"
    fi
    rm -f "${curl_err}"
    return 1
  fi
  rm -f "${curl_err}"

  if [[ "${sourced}" -eq 1 ]]; then
    # shellcheck disable=SC1090
    source "${PROXY_FILE}"
    if [[ "${https_proxy}" != "${PROXY_URL}" ]]; then
      echo "代理设置失败: 当前会话未带上 https_proxy"
      return 1
    fi
    echo "当前会话已带上代理: https_proxy=${https_proxy}"
  elif ! feed_current_shell "source '${PROXY_FILE}'"; then
    echo "代理设置失败: 当前会话未能自动 source ${PROXY_FILE}"
    return 1
  else
    echo "当前会话已自动 source ${PROXY_FILE}"
  fi

  echo "shell 配置: ${PROXY_FILE}"
  echo "apt: ${APT_PROXY_FILE}"
  echo "containerd: active，HTTP_PROXY=${PROXY_URL}"
  echo "连通性: https://www.google.com 返回 HTTP ${http_code}"
  echo "代理设置成功"
  return 0
}

main
status=$?
if [[ "${sourced}" -eq 0 ]]; then
  exit "${status}"
fi
return "${status}"
