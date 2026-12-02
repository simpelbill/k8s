#!/bin/bash
# 取消 master 或 worker 上由 proxy-set.sh 写入的代理，并让当前登录会话立刻去掉。

PROXY_URL="http://192.168.100.1:7897"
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

# 脚本在子进程里 unset 影响不到当前登录会话。把命令送进当前终端，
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

remove_login_hook() {
  [[ -f "${BASHRC}" ]] || return 0
  local tmp
  tmp="$(mktemp)"
  awk '
    /^# proxy-dir begin$/ { skip=1; next }
    /^# proxy-dir end$/ { skip=0; next }
    skip { next }
    { print }
  ' "${BASHRC}" > "${tmp}"
  mv "${tmp}" "${BASHRC}"
}

main() {
  if [[ "$(id -u)" -ne 0 ]]; then
    echo "代理取消失败: 请用 root 执行"
    return 1
  fi

  if ! remove_login_hook; then
    echo "代理取消失败: 无法从 ${BASHRC} 去掉同目录 proxy.sh"
    return 1
  fi

  rm -f "${DROPIN_FILE}" "${APT_PROXY_FILE}"
  rmdir "${DROPIN_DIR}" 2>/dev/null || true

  if [[ -f "${DROPIN_FILE}" || -f "${APT_PROXY_FILE}" ]]; then
    echo "代理取消失败: 配置文件仍在"
    return 1
  fi

  # 刚删掉 drop-in 时 systemctl cat 会因片段丢失而失败，不能用它判断服务在不在。
  if [[ "$(systemctl show -p LoadState --value containerd 2>/dev/null)" == "loaded" ]]; then
    if ! systemctl daemon-reload; then
      echo "代理取消失败: systemctl daemon-reload 失败"
      return 1
    fi
    if ! systemctl restart containerd; then
      echo "代理取消失败: containerd 重启失败"
      return 1
    fi
    if ! systemctl is-active --quiet containerd; then
      echo "代理取消失败: containerd 未处于 active"
      return 1
    fi

    local env_line
    env_line="$(systemctl show containerd --property=Environment --no-pager)"
    if [[ "${env_line}" == *"${PROXY_URL}"* ]]; then
      echo "代理取消失败: containerd 仍加载 ${PROXY_URL}"
      echo "${env_line}"
      return 1
    fi
    echo "containerd: active，已去掉 ${PROXY_URL}"
  else
    echo "未找到 containerd，已跳过服务重载"
  fi

  if [[ "${sourced}" -eq 1 ]]; then
    unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY
    if [[ -n "${https_proxy:-}${HTTPS_PROXY:-}" ]]; then
      echo "代理取消失败: 当前会话仍有代理变量"
      return 1
    fi
    echo "当前会话的代理变量已清除"
  elif ! feed_current_shell "unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY"; then
    echo "代理取消失败: 当前会话未能自动去掉代理变量"
    return 1
  else
    echo "当前会话已自动去掉代理变量"
  fi

  echo "已保留: ${PROXY_FILE}"
  echo "已从 ${BASHRC} 去掉自动加载"
  echo "已删除: ${DROPIN_FILE}"
  echo "已删除: ${APT_PROXY_FILE}"
  echo "代理取消成功"
  return 0
}

main
status=$?
if [[ "${sourced}" -eq 0 ]]; then
  exit "${status}"
fi
return "${status}"
