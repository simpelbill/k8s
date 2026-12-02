# 在三台 VMware 虚拟机上部署官方 Kubernetes

换会话先读 [progress.yaml](progress.yaml)。从 `next` 继续，不要重做 `status: done` 的步骤。一步做到哪看 `note`。要用 IP、账号、网段、版本、组件落点时再读 [cluster.yaml](cluster.yaml)。本文件是做法，做到哪一步再看对应小节。

`issues/resolved/` 默认不读。只有 `blocked_by` 里有文件名，或同一步再次失败时，才打开那一个文件，或按 `step` 在 `issues/` 里搜。

出问题就在 `issues/open/` 新建 `日期-步骤-短名.yaml`，只写 `at`、`step`、`symptom`、`cause`、`fix`，每段一两句，不贴命令输出。把 `phase` 改为 `blocked`，文件名写入 `blocked_by`。解决后把文件移到 `issues/resolved/`，清空 `blocked_by`。没出错、只是这步还没做完，只改 `note`。若解决办法会改变以后的做法，把结论写进本文件或 `cluster.yaml`，问题文件里留一句指针即可。

## 结论

实验集群，不是生产配置。Master 是 4 核 / 6G / 60G SSD，两个 worker 是 4 核 / 4G / 60G SSD。控制面加 Flannel、CoreDNS 按大约 2–2.5G 估算，6G 的 master 再加 metrics-server、ingress-nginx、local-path 后有余量。这是单控制面，`k8s-master` 挂了整个 API 就不可用。

节点网段 `192.168.100.0/24`，Pod 网段 `10.244.0.0/16`，Service 网段 `10.96.0.0/12`。Flannel 清单里的 `Network` 默认就是 `10.244.0.0/16`，与节点网段不重叠，不用改。

三台都是 Ubuntu 24.04，宿主机已能 ping 通，SSH 22 端口开放。Kubernetes 用 1.37，小版本以第一台成功装上的 kubeadm 包为准，写入 `cluster.kubernetes_patch`，另外两台用同一个版本，然后 `apt-mark hold`。登录账号和硬件以 `cluster.yaml` 为准。`cluster.yaml` 含 root 密码，不要推到公开仓库，也不要抄进脚本。

## 组件落在哪

master 保留 control-plane 污点。固定在 master 上的是 etcd、kube-apiserver、kube-controller-manager、kube-scheduler。三台都有 containerd、kubelet、kubeadm、kubectl，以及 DaemonSet 形式的 kube-proxy 和 kube-flannel。Flannel 的 DaemonSet 容忍 control-plane 污点，三台都会跑。

coredns、metrics-server、ingress-nginx-controller、local-path-provisioner 是单副本，只会跑在 `k8s-w1` 或 `k8s-w2` 其中一个。名单只在 `cluster.yaml` 的 `components.single_replica` 记一处，装完后把 `node` 填成实际 worker。

## 要装什么

三台都做：

- 关闭 swap，加载 `overlay`、`br_netfilter`，打开 `ip_forward` 和 bridge netfilter
- 确认时间已同步（`timedatectl`），避免访问镜像时证书因时间不对失败
- Ubuntu 24.04 自带源里的 containerd，`SystemdCgroup = true`，pause 镜像改成与 kubeadm 一致的版本
- containerd 不改镜像名，也不写国内镜像加速。拉取走 `/etc/systemd/system/containerd.service.d/http-proxy.conf` 里的 `HTTP_PROXY` / `HTTPS_PROXY`，地址是 `cluster.yaml` 的 `proxy`
- root 的 shell 代理是 `/root/proxy/proxy.sh`，由 `/root/.bashrc` 加载。apt 用 Ubuntu 官方源 `http://archive.ubuntu.com/ubuntu` 和 `http://security.ubuntu.com/ubuntu`；kubelet / kubeadm / kubectl 用 `https://pkgs.k8s.io/core:/stable:/v1.37/deb/`。apt 经 `/etc/apt/apt.conf.d/95proxy` 走同一只代理
- `/etc/hosts` 写入三个主机名，并校正 hostname
- 若 `ufw` 开着则关掉，避免拦住 6443、10250 和 Flannel VXLAN 的 UDP 8472

只在 master 上做：

- `kubeadm init`，advertise 地址 `192.168.100.10`，控制面镜像仓库 `registry.k8s.io`
- 把 `kubeadm join` 命令存到 `deploy/join.sh`。token 不写进本文件和 `cluster.yaml`
- Flannel v0.28.10。用发布页上的 `kube-flannel.yml`，地址在 `cluster.yaml` 的 `cni_manifest`。`Network` 保持 `10.244.0.0/16`，封装用 VXLAN。镜像是 `ghcr.io/flannel-io/flannel:v0.28.10` 和 `ghcr.io/flannel-io/flannel-cni-plugin:v1.9.1-flannel3`
- metrics-server，加上 `--kubelet-insecure-tls`
- ingress-nginx 的 baremetal 清单（Service 是 NodePort）
- Rancher local-path-provisioner，并设为默认 StorageClass
- kubeconfig 放到 root、`leo`，以及本目录一份（不提交私钥、join 命令和 kubeconfig）

worker 只执行 `kubeadm join`。后面的步骤失败时不要 `kubeadm reset`，除非 init 本身失败，并且问题文件里写了要重置。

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

## 怎么从这台 Windows 上去部署

用 Python 3.12 安装 `paramiko`，读取 `cluster.yaml` 里的 root 密码连上一次，把本机生成的 ed25519 公钥写进 `/root/.ssh/authorized_keys`。之后用密钥执行 bash。私钥放在 `deploy/keys/`，不写进仓库。密码不写进脚本。脚本应可重复执行：已经完成的节点跳过，不把集群推倒重来。

脚本顺序和这一步算完成的标准：

1. `scripts/00-ssh-bootstrap.py`：三台都能用密钥登录，并且能经 `cluster.yaml` 的 `proxy` 访问外网。不通就停，在 `issues/open/` 记一条。这时需要给虚拟机加一块能上网的网卡，并确认宿主机上的代理在听 `192.168.100.1:7897`。
2. `scripts/01-node-prep.sh`：三台 swap 已关，内核模块和转发已开，containerd 在跑，kubelet / kubeadm / kubectl 为同一个 1.37 小版本并已 hold。
3. `deploy/kubeadm-init.yaml`：集群参数与 `cluster.yaml` 的网段、镜像仓库一致。
4. `scripts/02-master-init.sh`：master Ready，`kube-flannel` Pod Running，kubeconfig 已拷回，`deploy/join.sh` 已生成。
5. `scripts/03-worker-join.sh`：两台 worker 都是 Ready。
6. `scripts/04-addons.sh`：metrics-server、ingress-nginx、local-path 已安装，`single_replica` 的 `node` 已填好。
7. `scripts/05-verify.sh`：三个节点 Ready，系统 Pod Running，默认 StorageClass 是 `local-path`，一个带 PVC 的 nginx 经 Ingress 的 NodePort 访问通。NodePort 在任意节点上都能访问。

清单在宿主机下载后拷到 master。节点上的 `curl` 和 apt 走同一只代理访问 GitHub、`pkgs.k8s.io` 和官方镜像仓库，不改用国内镜像。拉镜像失败时先看 containerd 是否带上 `HTTP_PROXY`，以及 `/etc/containerd/certs.d` 里是否还留着旧的 `hosts.toml`。不改集群参数重来。

## 做完后要看到什么

- `kubectl get nodes` 三台都是 Ready
- `kubectl top nodes` 有数据
- 默认 StorageClass 是 `local-path`
- Ingress 通过 NodePort 访问，任意节点均可
