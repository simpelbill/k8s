# 手工部署 Kubernetes

本文是 [PLAN.md](PLAN.md) 里那一套集群的手工做法。自动部署仍以 `PLAN.md` 的脚本顺序为准，本文不改那些约定，也不改 [cluster.yaml](cluster.yaml) 里已经写好的网段、版本、镜像和组件选型。

用 SSH 登录三台虚拟机，按下面的顺序在节点上执行命令。每节末尾都有「这步算做完」的检查。检查没过就停在这一节，按 `PLAN.md` 把问题写到 `issues/open/`，不要跳到后面，也不要改集群参数重来。

手工做完不必改 `PLAN.md` 和 [progress.yaml](progress.yaml)。自动脚本仍从 `progress.yaml` 的 `next` 继续。装完后只回填 `cluster.yaml` 里两个本来就是空的结果：`cluster.kubernetes_patch`，以及 `components.single_replica` 每一项的 `node`。

登录用 `cluster.yaml` 里 root 的密码。密码、`kubeadm join` 的 token、kubeconfig 私钥都不要写进本文、`PLAN.md` 或 `cluster.yaml`。`/root/join.sh` 和 `/etc/kubernetes/admin.conf` 留在 master 上，不要拷进本目录。

节点上的安装、改配置、`systemctl` 启动都在 root 登录壳里做。`kubeadm init`、`kubeadm join`、kubelet 和 containerd 都要求 root，这是本实验最稳的执行方式。下文的 bash 直接执行，命令前面不加 `sudo`。

先 `ssh root@节点IP`。登录后确认：

```bash
id -u
echo "$HOME"
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=l
```

`id -u` 应为 `0`，`HOME` 应为 `/root`。这两个 `export` 让 apt 在 SSH 里遇到 needrestart 或 debconf 时继续，不再停下来等按键。每个新的 root 登录壳都要再执行一次。

root 的 SSH 被 sshd 拒绝时，用 `cluster.yaml` 里的 `leo` 登录，只执行一次 `sudo -i`，进入 root 登录壳后从上面的确认命令开始。在 `leo` 的 shell 里对每条命令加 `sudo` 时，`HOME` 可能仍是 `/home/leo`，`kubectl` 会找不到 `/root/.kube/config`。

这是实验集群，单控制面。`k8s-master` 停了，API 就不可用。master 保留 `node-role.kubernetes.io/control-plane:NoSchedule` 污点。

```mermaid
flowchart LR
  win[Win11_host]
  master[k8s_master_192.168.100.10]
  w1[k8s_w1_192.168.100.11]
  w2[k8s_w2_192.168.100.12]
  win -->|SSH_root| master
  win -->|SSH_root| w1
  win -->|SSH_root| w2
  w1 -->|kubelet_6443| master
  w2 -->|kubelet_6443| master
  master -->|Flannel_VXLAN_8472| w1
  master -->|Flannel_VXLAN_8472| w2
```

## 参数

这些值以 `cluster.yaml` 为准。命令里需要填写时，用这里的字面量，不要另选网段或仓库。

| 项 | 值 |
| --- | --- |
| master | `k8s-master`，`192.168.100.10`，4 核 / 6G / 60G SSD |
| worker | `k8s-w1` `192.168.100.11`，`k8s-w2` `192.168.100.12`，各 4 核 / 4G / 60G SSD |
| 系统 | Ubuntu 24.04，SSH 22 |
| 节点网段 | `192.168.100.0/24` |
| Pod 网段 | `10.244.0.0/16` |
| Service 网段 | `10.96.0.0/12` |
| Kubernetes | 1.37。小版本以 master 上第一次 apt 装到的 kubeadm 为准，三台相同并 `apt-mark hold` |
| 运行时 | Ubuntu 源里的 containerd，`SystemdCgroup = true` |
| 控制面镜像 | `registry.k8s.io` |
| CNI | Flannel v0.28.10，VXLAN，UDP 8472，清单里的 `Network` 保持 `10.244.0.0/16` |
| Ubuntu 源 | `http://archive.ubuntu.com/ubuntu`，安全更新 `http://security.ubuntu.com/ubuntu` |
| Kubernetes apt | `https://pkgs.k8s.io/core:/stable:/v1.37/deb/` |
| 代理 | `http://192.168.100.1:7897` |
| 不走代理 | `localhost,127.0.0.1,192.168.100.0/24,10.244.0.0/16,10.96.0.0/12,.svc,.cluster.local` |
| shell 代理 | `/root/proxy/proxy.sh`，由 `/root/.bashrc` 在 `# proxy-dir begin` 与 `# proxy-dir end` 之间加载 |
| apt 代理 | `/etc/apt/apt.conf.d/95proxy` |
| containerd 代理 | `/etc/systemd/system/containerd.service.d/http-proxy.conf` |

访问 Docker Hub、`registry.k8s.io`、`ghcr.io`、`quay.io`、GitHub、`pkgs.k8s.io` 和 Ubuntu 官方源时走这只代理。镜像名保持上游原名，不写 `hosts.toml` 把仓库转到别处。`不走代理` 只排除节点、Pod 和 Service 网段；上面这些外网地址不在这份名单里。

组件落点：

- 三台都有 containerd、kubelet、kubeadm、kubectl，以及 DaemonSet 形式的 kube-proxy、kube-flannel。
- 只在 master 上：etcd、kube-apiserver、kube-controller-manager、kube-scheduler。
- 单副本，装完后落在某一个 worker：coredns、metrics-server、ingress-nginx-controller、local-path-provisioner。  


解释：DaemonSet 会在每个符合条件的节点上各跑一个 Pod。新节点加入后，上面自动再起一个；节点离开后，对应的 Pod 随之删掉。kube-proxy 和 kube-flannel 用这种形式，所以下面写「三台都有」。后面的 coredns 等是 Deployment，副本数固定，由调度器选节点。



下面除了特别标明「只在 master」或「只在两台 worker」的章节，同一段命令要在 `192.168.100.10`、`.11`、`.12` 各做一遍。清单下载、核对和 `kubectl apply` 都在 master 上做。

## 1. 开工前

登录三台虚拟机，确认它们互相能通，并且能经代理打开外网。密码用 `cluster.yaml` 里 root 的 `password`。代理要已经在宿主机 `192.168.100.1:7897` 上监听。

在每台虚拟机上：

```bash
ping -c 2 192.168.100.10
ping -c 2 192.168.100.11
ping -c 2 192.168.100.12
curl -fsSL -o /dev/null -w '%{http_code}\n' --proxy http://192.168.100.1:7897 https://www.google.com
```

这步算做完：每台的三次 ping 都通，三条 `curl` 都打印 `200` 或 `301`、`302`。打印的不是这几个码，或连接超时，就停。按 `PLAN.md` 给这台虚拟机加一块能上网的网卡，并确认宿主机代理在听，通了再继续。

## 2. 三台都做：主机名、内核、时间和防火墙

### 主机名和 hosts

只在对应的那台机器上设置主机名：

```bash
# 只在 192.168.100.10
hostnamectl set-hostname k8s-master

# 只在 192.168.100.11
hostnamectl set-hostname k8s-w1

# 只在 192.168.100.12
hostnamectl set-hostname k8s-w2
```

三台都把 `127.0.1.1` 上的主机名注释掉，再写入三台的真实地址。kubelet 会读 `/etc/hosts`，主机名若指回 `127.0.1.1`，节点会把自己认成回环地址。

```bash
sed -i '/^127\.0\.1\.1/s/^/#/' /etc/hosts
grep -q '192.168.100.10[[:space:]]k8s-master' /etc/hosts || cat >> /etc/hosts <<'EOF'
192.168.100.10 k8s-master
192.168.100.11 k8s-w1
192.168.100.12 k8s-w2
EOF
```

云镜像重启后可能把主机名改回去。有 `/etc/cloud/cloud.cfg` 时，把里面的 `preserve_hostname` 设成 `true`。没有这一行就在文件末尾加上 `preserve_hostname: true`。

```bash
hostname
getent hosts k8s-master k8s-w1 k8s-w2
```

`hostname` 必须是这台机器自己的名字。`getent` 必须打出 `.10`、`.11`、`.12` 三个地址，不能打出 `127.0.0.1` 或 `127.0.1.1`。

### 关闭 swap

```bash
swapoff -a
sed -i -E '/^[^#].*[[:space:]]swap[[:space:]]/ s/^/#/' /etc/fstab
swapon --show
free -h
```

`swapon --show` 没有输出，`free -h` 里 Swap 为 0。

### 内核模块和转发

```bash
cat >/etc/modules-load.d/k8s.conf <<'EOF'
overlay
br_netfilter
EOF
modprobe overlay
modprobe br_netfilter

cat >/etc/sysctl.d/k8s.conf <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
sysctl --system
```

检查：

```bash
lsmod | grep -E 'overlay|br_netfilter'
sysctl net.bridge.bridge-nf-call-iptables net.bridge.bridge-nf-call-ip6tables net.ipv4.ip_forward
```

三个 sysctl 的值都是 `1`。`overlay` 和 `br_netfilter` 都在 `lsmod` 里。

### 时间

```bash
timedatectl status
```

看到 `System clock synchronized: yes` 再继续。若是 `no`：

```bash
timedatectl set-ntp true
systemctl enable --now systemd-timesyncd
timedatectl status
```

同步仍是 `no` 时，用 `date` 和当前实际时间对比。相差超过一两分钟，先把虚拟机时间改正确。证书校验会因为时间不对失败，apt 和镜像都会跟着失败。

### 防火墙

```bash
ufw status
```

状态已经是 `inactive` 就不用动。状态是 `active` 时关掉，避免拦住 API `6443`、kubelet `10250` 和 Flannel VXLAN 的 UDP `8472`：

```bash
ufw disable
ufw status
```

这步算做完：三台主机名和 `/etc/hosts` 正确，swap 已关，两个模块已加载，三个 sysctl 为 1，时间已同步，ufw 为 inactive。

## 3. 三台都做：官方 apt、代理和 containerd

先写上代理，再换 Ubuntu 官方源，然后装 containerd。pause 镜像先不动，等第 4 节 master 装上 kubeadm 之后，三台再写成同一个镜像名。不创建 `hosts.toml`，镜像名保持 `docker.io/...`、`quay.io/...`、`registry.k8s.io/...`、`ghcr.io/...`，由 containerd 经代理访问上游。

### 代理

当前这个 root 登录壳，以及以后的 root 登录壳，都要带上代理。shell 读 `/root/proxy/proxy.sh`。apt 读自己的配置，不读 shell 变量。containerd 的 drop-in 等服务装好后再写。

```bash
mkdir -p /root/proxy
cat >/root/proxy/proxy.sh <<'EOF'
export http_proxy=http://192.168.100.1:7897
export https_proxy=http://192.168.100.1:7897
export HTTP_PROXY=http://192.168.100.1:7897
export HTTPS_PROXY=http://192.168.100.1:7897
export no_proxy=localhost,127.0.0.1,192.168.100.0/24,10.244.0.0/16,10.96.0.0/12,.svc,.cluster.local
export NO_PROXY="${no_proxy}"
EOF
chmod 644 /root/proxy/proxy.sh
touch /root/.bashrc
awk '
  /^# proxy-dir begin$/ { skip=1; next }
  /^# proxy-dir end$/ { skip=0; next }
  skip { next }
  { print }
' /root/.bashrc > /tmp/bashrc.proxy
cat /tmp/bashrc.proxy > /root/.bashrc
cat >>/root/.bashrc <<'EOF'
# proxy-dir begin
. /root/proxy/proxy.sh
# proxy-dir end
EOF
rm -f /tmp/bashrc.proxy
source /root/proxy/proxy.sh
install -d /etc/apt/apt.conf.d
cat >/etc/apt/apt.conf.d/95proxy <<'EOF'
Acquire::http::Proxy "http://192.168.100.1:7897";
Acquire::https::Proxy "http://192.168.100.1:7897";
EOF
chmod 644 /etc/apt/apt.conf.d/95proxy
```

`echo "$https_proxy"` 应打印 `http://192.168.100.1:7897`。`/root/.bashrc` 里应有 `. /root/proxy/proxy.sh`。新开的 root 登录壳会读到它。已经打开的壳要再 `source /root/proxy/proxy.sh` 一次。`/etc/profile.d` 里不放这份文件。

### Ubuntu 24.04 源

Ubuntu 24.04 用 deb822，文件一般是 `/etc/apt/sources.list.d/ubuntu.sources`。若 `/etc/apt/sources.list` 里还有未注释的 `archive.ubuntu.com` 或 `security.ubuntu.com`，把那些行注释掉，避免和下面的文件各列一遍。

```bash
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=l
cp -a /etc/apt/sources.list.d/ubuntu.sources /root/ubuntu.sources.bak 2>/dev/null || true
cat >/etc/apt/sources.list.d/ubuntu.sources <<'EOF'
Types: deb
URIs: http://archive.ubuntu.com/ubuntu
Suites: noble noble-updates noble-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: http://security.ubuntu.com/ubuntu
Suites: noble-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
apt-get update
apt-get install -y ca-certificates curl gnupg containerd socat conntrack iptables ethtool
```

`apt-get update` 要能跑完。容器运行时用这份系统源里的 containerd，不要再装 docker。

### containerd：systemd cgroup 和代理

生成一份完整默认配置，再只改已经存在的那几项。containerd 1.x 和 2.x 的插件表名不同，以这台机器 `containerd config default` 打出来的内容为准。

```bash
mkdir -p /etc/containerd
containerd config default >/etc/containerd/config.toml
containerd --version
```

把 runc 的 systemd cgroup 打开：

```bash
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
grep -n SystemdCgroup /etc/containerd/config.toml
```

未注释的那一行必须是 `SystemdCgroup = true`。

CRI 的 registry `config_path` 保持单一目录 `/etc/containerd/certs.d`。这个目录留空，不在里面写镜像加速。先带上表头看生成文件里有哪些 `config_path`：

```bash
grep -n -B 8 "config_path" /etc/containerd/config.toml
```

`grep` 会打出好几处。只看 CRI registry 那一张表，按上面的表头认：

```toml
# containerd 1.x
[plugins."io.containerd.grpc.v1.cri".registry]

# containerd 2.x
[plugins."io.containerd.cri.v1.images".registry]
```

这一行要是单一目录 `/etc/containerd/certs.d`。containerd 2.2 默认常写成：

```toml
config_path = '/etc/containerd/certs.d:/etc/docker/certs.d'
```

冒号后面这一整串不会被当成两个目录。把 CRI registry 这一行改成：

```toml
config_path = '/etc/containerd/certs.d'
```

同一份 `grep` 里，`[plugins.'io.containerd.transfer.v1.local']` 下面那个 `config_path = ''` 也改成同一个目录。kubelet 的拉取走这个插件。`plugin_config_path` 是 NRI，不要动。

```toml
[plugins.'io.containerd.transfer.v1.local']
  config_path = '/etc/containerd/certs.d'
```

kubelet 拉镜像时由 containerd 进程发出请求，读的是服务上的环境变量，不读当前 shell。不要在 `/etc/containerd/certs.d` 里写 `hosts.toml`。

```bash
mkdir -p /etc/systemd/system/containerd.service.d
cat >/etc/systemd/system/containerd.service.d/http-proxy.conf <<'EOF'
[Service]
Environment="HTTP_PROXY=http://192.168.100.1:7897"
Environment="HTTPS_PROXY=http://192.168.100.1:7897"
Environment="NO_PROXY=localhost,127.0.0.1,192.168.100.0/24,10.244.0.0/16,10.96.0.0/12,.svc,.cluster.local"
EOF
chmod 644 /etc/systemd/system/containerd.service.d/http-proxy.conf
systemctl daemon-reload
```

先确认配置能被解析，再重启：

```bash
containerd config dump >/dev/null
systemctl enable --now containerd
systemctl restart containerd
systemctl is-active containerd
ls -l /var/run/containerd/containerd.sock
```

`config dump` 报错就先不要重启，回到 `/etc/containerd/config.toml` 把改坏的引号或表名恢复成 `containerd config default` 里的写法。`is-active` 应为 `active`，sock 文件要在。`systemctl show containerd --property=Environment --no-pager` 里要有 `HTTP_PROXY=http://192.168.100.1:7897`。`/etc/containerd/certs.d` 下不应有 `hosts.toml`。

pause 这一行先保持默认。第 4 节会把它换成 kubeadm 打出来的那条镜像。

### Kubernetes 1.37 的 apt 源

三台都加上官方 v1.37 仓库。这一节先不安装 kubelet。master 在第 4 节安装仓库里的当前包，worker 在第 6 节安装和 master 相同的 deb 版本。`curl` 走当前 shell 的 `https_proxy`，`apt-get` 走前面写的 `95proxy`。

```bash
install -m 0755 -d /etc/apt/keyrings
rm -f /etc/apt/keyrings/kubernetes-apt-keyring.gpg
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key \
  | gpg --batch --yes --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
chmod 644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.37/deb/ /' \
  >/etc/apt/sources.list.d/kubernetes.list
chmod 644 /etc/apt/sources.list.d/kubernetes.list
apt-get update
apt-cache madison kubeadm | head
```

这步算做完：三台 `systemctl is-active containerd` 都是 `active`，containerd 的环境里有 `HTTP_PROXY=http://192.168.100.1:7897`，没有 `hosts.toml`，`apt-cache madison kubeadm` 能列出 `1.37` 的包。

## 4. 只在 master：安装 1.37、改 pause、kubeadm init

以下命令只在 `192.168.100.10` 执行。

### 安装并记下小版本

```bash
apt-get install -y kubelet kubeadm kubectl
apt-mark hold kubelet kubeadm kubectl
systemctl enable kubelet
kubeadm version -o short
dpkg-query -W -f '${Package} ${Version}\n' kubelet kubeadm kubectl
apt-mark showhold
```

`kubeadm version -o short` 的输出形如 `v1.37.x`。把这个字符串填进 `cluster.yaml` 的 `cluster.kubernetes_patch`（现在是空字符串）。`dpkg-query` 打出的三个 Version 必须是同一个 upstream 版本，例如都是 `1.37.x-1.1`。后面 worker 要安装这个精确的 deb 版本，不要各自 `apt-get install` 成不同的小版本。

`apt-mark showhold` 里要有 kubelet、kubeadm、kubectl。kubelet 此时还没有 kubeadm 配过的节点，`systemctl status kubelet` 出现重启是预期现象，先不要 `kubeadm reset`。

### 把 pause 改成 kubeadm 的版本

```bash
PAUSE_IMAGE=$(kubeadm config images list \
  --kubernetes-version "$(kubeadm version -o short)" \
  --image-repository registry.k8s.io \
  | grep pause)
echo "$PAUSE_IMAGE"
grep -n pause /etc/containerd/config.toml
```

`echo` 打出的是一整条镜像名，仓库前缀是 `registry.k8s.io`。`grep pause` 会打出不止一行，只改引号里是镜像名的那一行：

- containerd 2.x：`sandbox = '...'`
- containerd 1.x：`sandbox_image = "..."`

`pause_threshold` 是另一项数值，不是镜像，不要动。例如 `echo` 得到 `registry.k8s.io/pause:3.10.2`，文件里是：

```toml
sandbox = 'registry.k8s.io/pause:3.10.1'
pause_threshold = 0.02
```

只把 `sandbox` 改成 `echo` 的那条，版本以 `echo` 为准，保留原来的引号：

```toml
sandbox = 'registry.k8s.io/pause:3.10.2'
pause_threshold = 0.02
```

用变量改，避免手抄版本。这条只匹配 `sandbox` 或 `sandbox_image`：

```bash
sed -i -E "s|^([[:space:]]*sandbox(_image)? = )['\"].*['\"]|\\1'${PAUSE_IMAGE}'|" /etc/containerd/config.toml
grep -n pause /etc/containerd/config.toml
```

`sandbox` 那一行的引号里必须和 `echo "$PAUSE_IMAGE"` 相同。`pause_threshold` 仍是原来的数。

```bash
containerd config dump >/dev/null
systemctl restart containerd
systemctl is-active containerd
```

`config dump` 把当前配置解析一遍，输出丢掉。成功退出说明引号和表名没写坏；报错就先不要重启，回到 `config.toml` 改。`restart` 让正在运行的 containerd 重新读配置。`sandbox` 是启动时读的，不重启仍用原来的 pause 镜像。`is-active` 应打印 `active`。

把这条镜像名留在终端记录里，第 6 节 worker 上应得到同一条。

### 写 kubeadm 配置

用本机 kubeadm 打出的字段名，避免手写一份和已装版本不匹配的 API。这个文件只留在 master。

```bash
kubeadm config print init-defaults --component-configs KubeletConfiguration >/root/kubeadm-init.yaml
```

编辑 `/root/kubeadm-init.yaml`，只改下面这些值。打印结果里没有的字段不要自己加。

- 删掉整个 `bootstrapTokens` 段，让 `kubeadm init` 自己生成 token。
- 删掉 `nodeRegistration` 下面的 `taints: null`。这一行留着时，master 不会带 control-plane 污点。删掉后 kubeadm 会加上默认污点 `node-role.kubernetes.io/control-plane:NoSchedule`。
- `nodeRegistration.name` 设成 `k8s-master`。打印值已经是 `k8s-master` 就保持不变。
- `localAPIEndpoint.advertiseAddress`：`192.168.100.10`
- `localAPIEndpoint.bindPort`：`6443`（字段还在的话）
- `ClusterConfiguration.kubernetesVersion`：上一节 `kubeadm version -o short` 的原文，例如 `v1.37.2`
- `ClusterConfiguration.imageRepository`：`registry.k8s.io`
- `networking.podSubnet`：`10.244.0.0/16`。打印结果里没有这一键，就加在 `networking:` 下面
- `networking.serviceSubnet`：`10.96.0.0/12`
- `KubeletConfiguration.cgroupDriver`：`systemd`

改完核对：

```bash
grep -n -E 'advertiseAddress|kubernetesVersion|imageRepository|podSubnet|serviceSubnet|cgroupDriver|bootstrapTokens|taints|^[[:space:]]+name:' /root/kubeadm-init.yaml
kubeadm init phase preflight --config /root/kubeadm-init.yaml
```

`bootstrapTokens` 和 `taints` 不应再出现。`advertiseAddress` 是 `192.168.100.10`，`name` 是 `k8s-master`，`podSubnet` 是 `10.244.0.0/16`，`imageRepository` 是 `registry.k8s.io`，`cgroupDriver` 是 `systemd`。

preflight 通过后再初始化：

```bash
kubeadm init --config /root/kubeadm-init.yaml
```

命令成功退出后，终端里会有一条 `kubeadm join`。不要把这条命令抄进本文或 `cluster.yaml`。接着用下面的方式把它存到文件里。init 失败（命令非 0，并且还没有可用的 `/etc/kubernetes/admin.conf`）时，停在这里，按文末「什么时候才 kubeadm reset」处理。init 已经成功，后面的插件失败，不要 reset。

```bash
kubeadm join 192.168.100.10:6443 --token pcxtgj.s99ms1432ono9c0e \
        --discovery-token-ca-cert-hash sha256:ff829b4687f4de858631db3f2f5ecc686ee837855764aaabfd5f93372fd65a8c
```

### kubeconfig 和 join 命令

```bash
install -d -m 0700 /root/.kube
install -m 0600 /etc/kubernetes/admin.conf /root/.kube/config
if id leo >/dev/null 2>&1; then
  install -d -m 0755 -o leo -g "$(id -gn leo)" /home/leo/.kube
  install -m 0600 -o leo -g "$(id -gn leo)" /etc/kubernetes/admin.conf /home/leo/.kube/config
fi

kubeadm token create --print-join-command >/root/join.sh
chmod 700 /root/join.sh
kubectl get nodes
```

后面的 `kubectl` 继续在这个 root 登录壳里执行，它读的是 `/root/.kube/config`。`leo` 这个用户存在时，同一份 admin.conf 会另外放到 `/home/leo/.kube/config`；用户不存在就跳过，集群安装不因此停下。

此时 `kubectl get nodes` 里应有 `k8s-master`，状态可以先是 `NotReady`，装上 Flannel 后变为 `Ready`。master 上的污点 `node-role.kubernetes.io/control-plane:NoSchedule` 留着。`kubeadm init` 装上的 coredns 清单自带对这条污点的容忍，所以它这时可以已经在 master 上 `Running`。没有这条容忍的 Pod 不会调度到 master。污点和容忍的含义在第 6 节。第 7 节再把这条容忍从 coredns 上删掉。

```bash
kubectl describe node k8s-master | grep -i Taint
```

要能看到 `node-role.kubernetes.io/control-plane:NoSchedule`。

`/root/join.sh` 和 `/etc/kubernetes/admin.conf` 留在 master 上。这两个文件都含有密钥材料，不要拷进本目录，也不要贴进文档。

### 安装 Flannel v0.28.10

在 master 上下载清单并核对。发布文件地址是 `cluster.yaml` 的 `cni_manifest`：

`https://github.com/flannel-io/flannel/releases/download/v0.28.10/kube-flannel.yml`

```bash
curl -fL -o /root/kube-flannel.yml https://github.com/flannel-io/flannel/releases/download/v0.28.10/kube-flannel.yml
grep -n -F '10.244.0.0/16' /root/kube-flannel.yml
grep -n -F 'flannel:v0.28.10' /root/kube-flannel.yml
grep -n -F 'flannel-cni-plugin:v1.9.1-flannel3' /root/kube-flannel.yml
grep -n -F 'vxlan' /root/kube-flannel.yml
```

四条都要有输出再继续。`Network` 保持 `10.244.0.0/16`，封装保持 VXLAN，镜像名保持 `ghcr.io/flannel-io/flannel:v0.28.10` 和 `ghcr.io/flannel-io/flannel-cni-plugin:v1.9.1-flannel3`。不要改这个文件。

这条 `curl` 走当前 shell 的 `https_proxy`。新开的登录壳会经 `/root/.bashrc` 加载 `/root/proxy/proxy.sh`。已经打开、还没有这个变量的壳要先 `source /root/proxy/proxy.sh`，再下载同一份官方地址。不要改用国内镜像。下载后仍用上面四条关键字核对。仍然打不开时，按 `PLAN.md` 在 `issues/open/` 新建一个 yaml，写清 `at`、`step`、`symptom`、`cause`、`fix`。

在 master 上：

```bash
kubectl apply -f /root/kube-flannel.yml
kubectl -n kube-flannel rollout status daemonset/kube-flannel-ds --timeout=180s
kubectl get nodes
kubectl -n kube-flannel get pods -o wide
```

这步算做完：`k8s-master` 是 `Ready`；`kube-flannel` 的 Pod 在 master 上 `Running`；`/root/.kube/config` 和 `/root/join.sh` 在；`leo` 用户存在时 `/home/leo/.kube/config` 也在。DaemonSet 名字若不是 `kube-flannel-ds`，用 `kubectl -n kube-flannel get ds` 看实际名字，不要改清单重装。

控制面 Pod（etcd、kube-apiserver、kube-controller-manager、kube-scheduler）应在 `k8s-master` 上 `Running`。coredns 这时也可以是 `Running`，并且在 master 上。

## 5. 镜像拉不下来时先看这里

init 或后面的 Pod 卡在 `ImagePullBackOff` / `ErrImagePull` 时，先到这个 Pod 所在的节点上看 containerd 是否在走代理，以及 `/etc/containerd/certs.d` 里是否还留着 `hosts.toml`。留着的话，拉取会被转到文件里写的地址，而不是经代理去上游。删掉这些文件，重启 containerd，再删掉这个 Pod 让它重拉。不要改 `podSubnet`、`serviceSubnet`、`imageRepository`，不要 `kubeadm reset`，也不要再写镜像加速。

```bash
kubectl describe pod -n <namespace> <pod名>
systemctl show containerd --property=Environment --no-pager
find /etc/containerd/certs.d -name hosts.toml
grep -n pause /etc/containerd/config.toml
```

`Environment` 里要有 `HTTP_PROXY=http://192.168.100.1:7897` 和 `HTTPS_PROXY=http://192.168.100.1:7897`。没有就按第 3 节把 drop-in 写回去，`systemctl daemon-reload` 后重启 containerd。`find` 有输出就把这些 `hosts.toml` 删掉，三台都删，再重启 containerd。

`registry.k8s.io` 会再转到 `*.docker.pkg.dev`。代理生效时这两段都走代理。Events 里出现 `docker.pkg.dev` 且 `connection refused`，是 containerd 没带上代理，或者旧的 `hosts.toml` 还在把请求转走。pause 那一行应是 `registry.k8s.io/pause:`。

Flannel 的两个镜像走 `ghcr.io`。控制面、pause、coredns、kube-proxy 走 `registry.k8s.io`。metrics-server、ingress-nginx 也走 `registry.k8s.io`。local-path、验收用的 nginx 和 busybox 走 `docker.io`。

改完后在 master 上删掉 Pod，让它重拉。已经报过 `exceeded its progress deadline` 时，先 `rollout restart`，否则 `rollout status` 会马上失败：

```bash
kubectl delete pod -n <namespace> <pod名>
```

ingress-nginx 是 Deployment，命名空间 `ingress-nginx`，名字 `ingress-nginx-controller`。metrics-server 在 `kube-system`，名字 `metrics-server`。local-path 在 `local-path-storage`。不要改清单里的镜像名。

## 6. 两台 worker 加入

只在 `192.168.100.11` 和 `192.168.100.12` 上安装与 master 相同的包。三台都要 hold。

`<deb版本>` 换成 master 上已经装好的 deb 包版本。在 master 上执行第 4 节那条：

```bash
dpkg-query -W -f '${Package} ${Version}\n' kubelet kubeadm kubectl
```

Version 列就是要填的字符串，三个包必须相同，形如 `1.37.2-1.1`（没有前缀 `v`，末尾是 Debian 修订号）。把下面命令里的三处 `<deb版本>` 都换成这一列的原文再执行。`kubeadm version -o short` 打出的 `v1.37.x` 写进 `cluster.yaml` 的 `kubernetes_patch`；apt 这里用的是 `dpkg-query` 的 Version。

```bash
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=l
apt-get install -y \
  kubelet=<deb版本> \
  kubeadm=<deb版本> \
  kubectl=<deb版本>
apt-mark hold kubelet kubeadm kubectl
systemctl enable kubelet
kubeadm version -o short
dpkg-query -W -f '${Package} ${Version}\n' kubelet kubeadm kubectl
```

`kubeadm version -o short` 必须和 master 相同。`apt-get` 提示找不到该版本时，用 `apt-cache madison kubeadm` 找同一条 upstream 版本，仍对不上就停，不要装一个更新的小版本。

然后按第 4 节的同一条命令得到 pause，只改本机 `config.toml` 里的 `sandbox` 或 `sandbox_image`。`pause_threshold` 不要动。两条 worker 和 master 的镜像名要完全相同。

```bash
PAUSE_IMAGE=$(kubeadm config images list \
  --kubernetes-version "$(kubeadm version -o short)" \
  --image-repository registry.k8s.io \
  | grep pause)
echo "$PAUSE_IMAGE"
grep -n pause /etc/containerd/config.toml
```

改完后同样先解析配置，再重启，让这台 worker 用上新的 pause。`config dump` 报错就先不要重启。`is-active` 应打印 `active`。

```bash
containerd config dump >/dev/null
systemctl restart containerd
systemctl is-active containerd
```

在每台 worker 上，从 master 把 join 命令拷过来再执行。第一次连接会询问主机指纹，密码用 `cluster.yaml` 里 root 的密码。不要把 token 贴进文档。

```bash
scp root@192.168.100.10:/root/join.sh /root/join.sh
chmod 700 /root/join.sh
bash /root/join.sh
```

token 过期时（默认 24 小时），在 master 上重新生成，再在两台 worker 上执行上面的 `scp`。不要为了换 token 去 reset 集群。

```bash
kubeadm token create --print-join-command >/root/join.sh
chmod 700 /root/join.sh
```

在 master 上确认节点、Flannel 和 `kube-system`：

```bash
kubectl wait --for=condition=Ready node/k8s-w1 node/k8s-w2 --timeout=180s
kubectl get nodes -o wide
kubectl -n kube-flannel get pods -o wide
kubectl -n kube-system get pods -o wide
```

这四条都在 master 上执行。`kubectl wait` 阻塞到 w1、w2 变成 `Ready`，或 180 秒超时。后面三条 `get` 各看一层，所以要分开跑。`-n` 是命名空间：Flannel 装在 `kube-flannel`，控制面和集群自带组件在 `kube-system`。节点不属于命名空间，`get nodes` 不加 `-n`。`-o wide` 多打出 IP 和所在节点，用来核对 Pod 落在哪台机器上。

| 命令 | 看什么 |
| --- | --- |
| `kubectl get nodes -o wide` | 三台机器是否被集群接受 |
| `kubectl -n kube-flannel get pods -o wide` | Flannel 的 Pod |
| `kubectl -n kube-system get pods -o wide` | etcd、apiserver、controller-manager、scheduler、kube-proxy、coredns |

这些 Pod 各做一件事：

| Pod | 作用 | 跑在哪 |
| --- | --- | --- |
| etcd | 保存集群的全部状态，是 API 的数据库 | 只在 master |
| kube-apiserver | 提供 Kubernetes API。`kubectl` 和其余组件都通过它读写 | 只在 master |
| kube-controller-manager | 对照期望状态持续校正集群，例如副本数不够就补 Pod | 只在 master |
| kube-scheduler | 决定一个新建的 Pod 放到哪一台节点 | 只在 master |
| kube-proxy | 在本机实现 Service，把 ClusterIP、NodePort 的流量转到后面的 Pod | 三台各一个 |
| coredns | 集群 DNS。Pod 用它解析服务名，例如 `*.svc.cluster.local` | 这一节可以在 master |
| kube-flannel | 给 Pod 分配 `10.244.0.0/16` 里的地址，并用 VXLAN 让跨节点的 Pod 互通 | 三台各一个。它在 `kube-flannel`，不在 `kube-system` |

污点在节点上，容忍在 Pod 上。第 4 节删掉 `taints: null` 之后，kubeadm 给 master 加上污点 `node-role.kubernetes.io/control-plane:NoSchedule`。调度器看到这台节点有污点，就不会把普通 Pod 放上来。Pod 上如果写了与之对应的 toleration，就表示它接受这个污点，调度器可以把它放到这台节点。

coredns 上的这条容忍不是前面章节里手工加上的。`kubeadm init` 安装 coredns 时，Deployment 清单里自带对 `node-role.kubernetes.io/control-plane` 的 toleration，这样只有 master 的时候集群也能做 DNS。kube-proxy 和 kube-flannel 的 DaemonSet 同样自带这条容忍，所以它们在 master 上也会跑。业务 Pod 没有这条容忍，不会调度到 master。

因此 worker 还没加入时，coredns 就可以在 master 上 `Running`。kubeadm 默认是 2 个副本，所以这里通常有两行 `coredns-...`。已经在跑的 Pod 不会因为 w1、w2 后来加入而自己搬走。这一节两个 coredns 都在 `k8s-master` 上且 `Running`，算通过。第 7 节「单副本不要留在 master 上」再删掉 coredns 的这条容忍，让它重新调度到 w1 或 w2。master 上的污点保留。

这步算做完：三个节点都是 `Ready`；`kube-flannel` 有 3 个 `Running`，分别在 master、w1、w2；kube-proxy 三台各一个且 `Running`；etcd、kube-apiserver、kube-controller-manager、kube-scheduler 只在 master 上且 `Running`。coredns 是 `Running` 即可，这一节允许它仍在 master 上。

worker 加入失败时不要 `kubeadm reset`，除非当初是 master 的 init 本身失败，并且 `issues/` 里写了要重置。节点已经出现在 `kubectl get nodes` 里时，先看 kubelet 日志和 Flannel，不要拆掉重建。

```bash
journalctl -u kubelet -n 80 --no-pager
```

## 7. 插件

worker 都 Ready 之后再装。清单在 master 上下载并核对，然后在 master 上 `kubectl apply`。GitHub 不通时的处理方式和 Flannel 那一节相同。

### metrics-server

在 master 上：

```bash
curl -fL -o /root/metrics-server-components.yaml https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
```

编辑 `/root/metrics-server-components.yaml`。找到名为 `metrics-server` 的容器，在它的 `args` 列表末尾加一行，原有参数都保留：

```yaml
        args:
          - --cert-dir=/tmp
          - --kubelet-preferred-address-types=InternalIP,ExternalIP,Hostname
          - --kubelet-use-node-status-port
          - --metric-resolution=15s
          - --kubelet-insecure-tls
```

上面的前几行只是常见写法。文件里的原参数若和这里不同，以文件里的为准，只追加 `--kubelet-insecure-tls`。

metrics-server 用节点内网 IP 访问 kubelet 的 `10250` 拉 CPU、内存。kubeadm 签的证书通常只有主机名，没有这个 IP，默认校验会失败。这一行让它仍走 HTTPS，但不核对证书是不是签给该 IP。

```bash
grep -n kubelet-insecure-tls /root/metrics-server-components.yaml
kubectl apply -f /root/metrics-server-components.yaml
kubectl -n kube-system rollout status deployment/metrics-server --timeout=180s
```

这三行都在 master 上执行，顺序是先核对、再安装、再等待就绪。

`grep` 在刚改过的文件里查找 `--kubelet-insecure-tls`，并打出所在行号。有输出才说明这一行已经写进去，然后再执行下面的 `apply`。

`kubectl apply` 按这份清单创建 metrics-server。Deployment、访问 kubelet 用的权限，以及提供指标的 API，都会进集群，落在 `kube-system`。

`rollout status` 等到这个 Deployment 里的 Pod 已经按新清单更新并且就绪。最多等 180 秒，超时还没就绪就失败退出。成功时终端出现 `deployment "metrics-server" successfully rolled out`。

### ingress-nginx

用 baremetal 清单，Service 类型是 NodePort。版本固定为 controller v1.15.1。

在 master 上：

```bash
curl -fL -o /root/ingress-nginx-baremetal.yaml https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.15.1/deploy/static/provider/baremetal/deploy.yaml
grep -n -F 'type: NodePort' /root/ingress-nginx-baremetal.yaml
grep -n -F 'ingress-nginx-controller' /root/ingress-nginx-baremetal.yaml
```

`type: NodePort` 必须命中。命中的是 `LoadBalancer` 说明下错了清单，不要 apply。

`rollout status` 超时或报 `exceeded its progress deadline` 时，按第 5 节处理 `registry.k8s.io`。这个镜像会退回到 `docker.pkg.dev`，和前面已经拉成功的阿里云、`ghcr.io` 镜像不是同一条路径。

```bash
kubectl apply -f /root/ingress-nginx-baremetal.yaml
kubectl -n ingress-nginx rollout status deployment/ingress-nginx-controller --timeout=180s
kubectl -n ingress-nginx get svc ingress-nginx-controller
```

Service 的 TYPE 是 `NodePort`，80 端口对应一个 `30000`–`32767` 的 nodePort。

### local-path-provisioner

使用 v0.0.37，装上之后把它设成默认 StorageClass。

在 master 上：

```bash
curl -fL -o /root/local-path-storage.yaml https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.37/deploy/local-path-storage.yaml
grep -n -F 'name: local-path' /root/local-path-storage.yaml
grep -n -F 'rancher.io/local-path' /root/local-path-storage.yaml
grep -n -F 'v0.0.37' /root/local-path-storage.yaml
grep -n -F 'WaitForFirstConsumer' /root/local-path-storage.yaml
```

四条都要有输出再继续。

```bash
kubectl apply -f /root/local-path-storage.yaml
kubectl -n local-path-storage rollout status deployment/local-path-provisioner --timeout=180s
kubectl patch storageclass local-path --type merge -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
kubectl get storageclass
```

`local-path` 这一行带 `(default)`。这个 StorageClass 的 `volumeBindingMode` 是 `WaitForFirstConsumer`：还没有 Pod 使用 PVC 时，PVC 保持 `Pending`，这是预期现象。

### 单副本不要留在 master 上

四个单副本是 coredns、metrics-server、ingress-nginx-controller、local-path-provisioner。看它们实际跑在哪：

```bash
kubectl get pods -A -o wide | grep -E 'coredns|metrics-server|ingress-nginx-controller|local-path-provisioner'
```

已经在 `k8s-w1` 或 `k8s-w2` 上，就把该节点名填进 `cluster.yaml` 的 `components.single_replica`。只填 `node`，不要改 `name`，也不要在别的地方再写一份名单。

跑在 `k8s-master` 上，是因为清单里自带 control-plane 污点的容忍。污点和容忍的含义见第 6 节。编辑对应的 Deployment，删掉 key 为 `node-role.kubernetes.io/control-plane` 或 `node-role.kubernetes.io/master` 的 toleration，其他 toleration 保留：

| Pod | 编辑命令 |
| --- | --- |
| coredns | `kubectl -n kube-system edit deployment coredns` |
| metrics-server | `kubectl -n kube-system edit deployment metrics-server` |
| ingress-nginx-controller | `kubectl -n ingress-nginx edit deployment ingress-nginx-controller` |
| local-path-provisioner | `kubectl -n local-path-storage edit deployment local-path-provisioner` |

保存后等它重新调度：

```bash
kubectl -n kube-system rollout status deployment/coredns
kubectl -n kube-system rollout status deployment/metrics-server
kubectl -n ingress-nginx rollout status deployment/ingress-nginx-controller
kubectl -n local-path-storage rollout status deployment/local-path-provisioner
kubectl get pods -A -o wide | grep -E 'coredns|metrics-server|ingress-nginx-controller|local-path-provisioner'
```

四个都落到 worker 之后，再把实际节点写入 `cluster.yaml`。Flannel 和 kube-proxy 的 DaemonSet 必须继续容忍 control-plane，三台都要跑，不要删它们的 toleration，也不要去掉 master 的污点。

这步算做完：metrics-server、ingress-nginx-controller、local-path-provisioner 都是 `Running`，并且和 coredns 一样在 worker 上；`kubectl get storageclass` 里 `local-path` 是默认类；`cluster.yaml` 里四个 `node` 已填成实际 worker。

## 8. 验收

在 master 上确认节点、指标和默认存储类。metrics-server 刚就绪时，`top` 可能还要等一分钟。

```bash
kubectl get nodes
kubectl top nodes
kubectl get storageclass
kubectl get pods -A -o wide
```

三个节点都是 `Ready`。`kubectl top nodes` 三行都有 CPU 和内存数字。默认 StorageClass 是 `local-path`。

再用一个挂载 PVC 的 nginx，经 Ingress 的 NodePort 访问。在 master 上保存这份清单并应用：

```bash
cat >/root/demo-nginx.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: demo
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: nginx-html
  namespace: demo
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: local-path
  resources:
    requests:
      storage: 1Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: nginx
  namespace: demo
spec:
  replicas: 1
  selector:
    matchLabels:
      app: nginx
  template:
    metadata:
      labels:
        app: nginx
    spec:
      initContainers:
        - name: seed
          image: docker.io/library/busybox:1.36
          command: ["sh", "-c", "echo manual-ok > /html/index.html"]
          volumeMounts:
            - name: html
              mountPath: /html
      containers:
        - name: nginx
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
          volumeMounts:
            - name: html
              mountPath: /usr/share/nginx/html
      volumes:
        - name: html
          persistentVolumeClaim:
            claimName: nginx-html
---
apiVersion: v1
kind: Service
metadata:
  name: nginx
  namespace: demo
spec:
  selector:
    app: nginx
  ports:
    - port: 80
      targetPort: 80
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: nginx
  namespace: demo
spec:
  ingressClassName: nginx
  rules:
    - http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: nginx
                port:
                  number: 80
EOF
kubectl apply -f /root/demo-nginx.yaml
```

Ingress 的准入 Webhook 若还没就绪，这条 `apply` 会在 Ingress 上失败。等 `ingress-nginx-controller` 为 Running 后，把同一条 `kubectl apply` 再执行一次。

PVC 要等 Pod 调度后才绑定：

```bash
kubectl -n demo rollout status deployment/nginx --timeout=180s
kubectl -n demo get pvc,pod -o wide
```

`nginx-html` 为 `Bound`，nginx Pod 为 `Running`。然后对三个节点 IP 访问同一个 NodePort。在 master 上：

```bash
NP=$(kubectl -n ingress-nginx get svc ingress-nginx-controller -o jsonpath='{.spec.ports[?(@.name=="http")].nodePort}')
echo "$NP"
curl -fsS "http://192.168.100.10:${NP}/"
curl -fsS "http://192.168.100.11:${NP}/"
curl -fsS "http://192.168.100.12:${NP}/"
```

三次都输出 `manual-ok`。某台节点超时，而 Pod 已经 Running、另外两台能通，就查这台到 NodePort 的网络，以及 UDP `8472` 是否在三台之间通。不要改 Ingress 的类型，也不要改 Flannel 的 `Network`。

示例镜像拉取失败时，按第 5 节检查 containerd 的代理，并删掉还留着的 `hosts.toml`。

## 9. 什么时候才 kubeadm reset

后面的步骤失败时，不要 `kubeadm reset`。init 已经写出 `/etc/kubernetes/admin.conf`，并且 `kubectl get nodes` 能看到 master，就说明 init 已经完成。插件、加入、镜像这些失败都留在当前集群里修。

只有 init 命令本身失败，并且准备按 `issues/` 里的结论重做 init 时，才在 master 上重置：

```bash
kubeadm reset -f
systemctl restart containerd
```

重置会清掉这台机器上的集群证书和 etcd 数据。worker 若还没成功加入，不要对 worker 执行 reset。重置后从第 4 节的 `kubeadm init` 重新开始，第 3 节已经写好的 containerd 和 apt 源可以留着。

## 10. 做完时应对上的结果

- `kubectl get nodes`：`k8s-master`、`k8s-w1`、`k8s-w2` 都是 Ready
- `kubectl top nodes`：三台都有数据
- `kubectl get storageclass`：`local-path` 是默认 StorageClass
- 带 PVC 的 nginx 经 ingress-nginx 的 NodePort 访问，`.10`、`.11`、`.12` 都返回 `manual-ok`
- master 仍有 control-plane 污点
- `cluster.yaml` 的 `cluster.kubernetes_patch` 是 master 上的 kubeadm 小版本
- `components.single_replica` 的四个 `node` 是实际跑着该 Pod 的 worker
- `/root/join.sh` 和 `/etc/kubernetes/admin.conf` 只留在 master 上，没有拷进本目录，也没有写进 `PLAN.md` 和 `cluster.yaml`

## 11. 用 Headlamp 看集群

第 8 节通过之后，可以在集群里加一个网页。浏览器打开节点 IP 就能看节点、Pod、日志和 YAML。这一节不改 `cluster.yaml`，也不进第 10 节的核对清单。

Headlamp 的镜像是 `ghcr.io/headlamp-k8s/headlamp:v0.46.0`，由 containerd 经代理拉取。清单里没有 control-plane 污点的容忍，Pod 会落到某台 worker 上。

在 master 上保存并应用：

```bash
cat >/root/headlamp.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: headlamp
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: headlamp
  namespace: headlamp
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: headlamp
  namespace: headlamp
spec:
  replicas: 1
  selector:
    matchLabels:
      app: headlamp
  template:
    metadata:
      labels:
        app: headlamp
    spec:
      serviceAccountName: headlamp
      containers:
        - name: headlamp
          image: ghcr.io/headlamp-k8s/headlamp:v0.46.0
          args:
            - "-in-cluster"
            - "-plugins-dir=/headlamp/plugins"
          ports:
            - name: http
              containerPort: 4466
          readinessProbe:
            httpGet:
              path: /
              port: http
---
apiVersion: v1
kind: Service
metadata:
  name: headlamp
  namespace: headlamp
spec:
  type: NodePort
  selector:
    app: headlamp
  ports:
    - name: http
      port: 80
      targetPort: http
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: headlamp-admin
  namespace: headlamp
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: headlamp-admin
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: headlamp-admin
    namespace: headlamp
EOF
kubectl apply -f /root/headlamp.yaml
kubectl -n headlamp rollout status deployment/headlamp --timeout=180s
```

`Deployment` 跑网页。`Service` 的类型是 `NodePort`，三台节点的同一个高端口都转到这个 Pod。`headlamp` 这个 ServiceAccount 只给 Pod 自己用。`headlamp-admin` 绑了 `cluster-admin`，后面生成的令牌用的是它。

`rollout status` 停在 `0 of 1 updated replicas are available` 时，Pod 还没就绪，多半是镜像还在拉。按第 5 节看这个 Pod 的 Events，以及它所在节点上 containerd 的 `HTTP_PROXY`。地址是 `ghcr.io` 且超时或 `connection refused` 时，删掉还留着的 `hosts.toml`，重启 containerd，再删掉 Pod：

```bash
find /etc/containerd/certs.d -name hosts.toml -delete
systemctl restart containerd
systemctl is-active containerd
```

回到 master：

```bash
kubectl -n headlamp delete pod -l app=headlamp
kubectl -n headlamp rollout status deployment/headlamp --timeout=180s
```

Pod 为 `Running` 后取出 NodePort。`80:` 后面那个 `30000`–`32767` 的端口就是网页端口：

```bash
kubectl -n headlamp get svc headlamp
```

在 Windows 浏览器打开 `http://192.168.100.10:这个端口/`。`.11` 和 `.12` 的同一端口也能开。

页面要填 ID 令牌。在 master 上给 `headlamp-admin` 建一个不会过期的令牌。这个 Secret 的类型是 `kubernetes.io/service-account-token`，控制面会把令牌写进 `data.token`。删掉这个 Secret 或删掉 `headlamp-admin` 之前，它一直有效。

```bash
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: headlamp-admin-token
  namespace: headlamp
  annotations:
    kubernetes.io/service-account.name: headlamp-admin
type: kubernetes.io/service-account-token
EOF
kubectl -n headlamp get secret headlamp-admin-token -o jsonpath='{.data.token}' | base64 -d
echo
```

刚创建时 `data.token` 可能还是空的，等一两秒再执行最后两行。终端打出一整行、以 `eyJ` 开头的字符串，整行贴进网页的 ID 令牌框。浏览器记住之后，关掉页面再打开不用重贴。令牌不要写进本文、`PLAN.md` 或 `cluster.yaml`。

这步算做完：`headlamp` 命名空间里的 Pod 是 `Running`，并且在 `k8s-w1` 或 `k8s-w2` 上；浏览器贴入令牌后能看到三台节点。
