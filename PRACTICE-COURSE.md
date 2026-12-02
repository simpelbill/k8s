# 在现有集群上把体系练通

[PRACTICE.md](PRACTICE.md) 是短操作手册，本文不替换它。本文在同一套集群上把「对象为什么存在」和「集群怎么把一次 apply 跑完」接起来，并补上排错、调度、滚动更新、DNS、有状态、权限和自动伸缩。

不重装集群，不改 [cluster.yaml](cluster.yaml)、[PLAN.md](PLAN.md)、[progress.yaml](progress.yaml)。安装步骤仍以 [MANUAL.md](MANUAL.md) 为准。

每一节使用自己的命名空间 `labNN`。做完删掉整个命名空间。系统命名空间只读。某一节做到一半要停，先做完该节清理再退出。练习 6 还会给节点打标签、cordon 和污点，清理命令会把这些痕迹去掉；这一节不要留到明天。

建议先做练习 0 和练习 1，再按编号往下。一天 1 到 2 节。

## 和短手册的对应

| 本文 | 短手册 | 这一节多出来的 |
| --- | --- | --- |
| 练习 0 | 练习 0 | 总览图 |
| 练习 1 | 无 | 控制面，以及一次 apply 的全过程 |
| 练习 2 | 练习 1 | 自测 |
| 练习 3 | 练习 2 | 级联删除、删掉 ReplicaSet 后它会回来 |
| 练习 4 | 无 | `dry-run`、`diff`、`status` 和 `managedFields` |
| 练习 5 | 练习 3 | 自测 |
| 练习 6 | 无 | nodeSelector、cordon、容忍。drain 只讲解、不执行 |
| 练习 7 | 练习 4 | 3 副本滚动、坏镜像卡住、按 revision 看历史 |
| 练习 8 | 练习 5 | DNS、`resolv.conf`、跨命名空间 |
| 练习 9 | 练习 6 | hosts 改到文末附录，正文只用 curl |
| 练习 10 | 练习 7 | 文件挂载会更新，环境变量不会 |
| 练习 11 | 练习 8 | Secret 挂成文件 |
| 练习 12 | 练习 9 | hosts 改到附录 |
| 练习 13 | 练习 10 | 一份清单，后面用 patch 只改探针 |
| 练习 14 | 练习 11 | QoS、Request 过大 Pending、内存 limit 触发 OOMKilled |
| 练习 15 | 无 | ImagePullBackOff、Endpoints 为空、CrashLoopBackOff，以及排错表 |
| 练习 16 | 练习 12 | local-path 把 Pod 钉在一台机器上 |
| 练习 17 | 练习 13 | 自测 |
| 练习 18 | 文末一笔带过 | CronJob |
| 练习 19 | 无 | StatefulSet 和 Headless Service |
| 练习 20 | 文末一笔带过 | HPA |
| 练习 21 | 无 | kubeconfig、ServiceAccount、RBAC |
| 练习 22 | 文末一笔带过 | NetworkPolicy 在 Flannel 上不会生效 |
| 练习 23 | 练习 14 | `get all`、`describe ingress`、`port-forward` |

## 一条请求怎么走到容器

本练习从现成镜像开始。自己的程序要先做成镜像，后面的链路才和这里相同。

```mermaid
flowchart LR
  img[镜像_nginx或busybox]
  dep[Deployment_练习3和7]
  pod[Pod_练习2]
  svc[Service_练习8]
  ing[Ingress_练习12和23]
  br[浏览器或curl]
  img --> dep
  dep --> pod
  pod --> svc
  svc --> ing
  ing --> br
```

| 环节 | 它解决的问题 | 哪一节 |
| --- | --- | --- |
| 镜像 | 进程和它依赖的文件 | 全程只用 `nginx:1.27` 和 `busybox:1.36` |
| Pod | 在某一台节点上把容器跑起来 | 练习 2 |
| Deployment | 维持个数、换版本、回滚 | 练习 3、7 |
| Service | Pod IP 会变，调用方需要稳定入口 | 练习 8、9 |
| Ingress | 按域名和路径把 HTTP 分给不同 Service | 练习 12、23 |

三层地址：

| 地址 | 谁在用 | 本集群 |
| --- | --- | --- |
| 节点 IP | Windows 浏览器、SSH | `192.168.100.10`、`.11`、`.12` |
| Service ClusterIP | 集群里的 Pod 互相访问 | `10.96.0.0/12` |
| Pod IP | 某一只 Pod | `10.244.0.0/16`，Flannel 分配 |

## 命令在哪执行

在 Windows 上打开终端，登录 master。后面的命令都在这台机器的 root 里执行。

```bash
ssh root@192.168.100.10
id -u
echo "$HOME"
```

`id -u` 是 `0`，`HOME` 是 `/root`。密码在 `cluster.yaml` 的 root 用户上，不要抄进这份文档。

`kubectl` 读的是 `/root/.kube/config`。用 `leo` 登录时先 `sudo -i`。停在 `/home/leo` 里时，`kubectl` 会找不到这个配置。

带 `cat > /root/labNN.yaml <<'EOF'` 的段落要整段粘贴。最后一行 `EOF` 顶格。这些命令是 master 上的 bash，不要在 Windows 的 PowerShell 里直接跑。

每条 `kubectl` 都带 `-n` 和本节的命名空间。不要执行 `kubectl config set-context` 去改默认命名空间。

一份 YAML 里可以有多个对象，对象之间用单独一行的 `---` 隔开。`kubectl apply -f` 按顺序各提交一次。每个对象都是四段：

| 字段 | 写什么 |
| --- | --- |
| `apiVersion` | 这组 API 的路径。`Pod`、`Service`、`ConfigMap`、`Secret`、`PersistentVolumeClaim` 用 `v1`。`Deployment`、`DaemonSet`、`StatefulSet` 用 `apps/v1`。`Job`、`CronJob` 用 `batch/v1`。`Ingress`、`NetworkPolicy` 用 `networking.k8s.io/v1`。`Role`、`RoleBinding` 用 `rbac.authorization.k8s.io/v1`。`HorizontalPodAutoscaler` 用 `autoscaling/v2` |
| `kind` | 对象种类 |
| `metadata` | 名字、命名空间、标签、annotation |
| `spec` | 期望。`status` 由集群填写 |

集群里实际有哪些 kind：

```bash
kubectl api-resources
kubectl explain deployment.spec
```

练习只用这两个镜像。节点上已有缓存时不会每次都拉：

- `docker.io/library/nginx:1.27`
- `docker.io/library/busybox:1.36`

`k8s-master` 带有 `node-role.kubernetes.io/control-plane:NoSchedule`。练习清单不写对这个污点的容忍，业务 Pod 只会到 `k8s-w1` 或 `k8s-w2`。

## 这些命名空间全程不动

- `kube-system`：控制面静态 Pod、CoreDNS、kube-proxy、metrics-server
- `kube-flannel`：Flannel
- `kube-public`、`kube-node-lease`
- `ingress-nginx`：已经装好的入口
- `local-path-storage`：默认 StorageClass `local-path`
- `headlamp`：网页控制台
- `default`：保持为空
- `demo`：若还在，是 [MANUAL.md](MANUAL.md) 验收留下的，本教程不使用

Headlamp 的网页端口：

```bash
kubectl -n headlamp get svc headlamp
```

`80:` 后面 `30000`–`32767` 的端口就是网页端口。令牌是 `headlamp` 命名空间里 ServiceAccount `headlamp-admin` 的令牌，练习 21 会讲它是什么。不要把令牌写进本文件。

下面这些命令会拆集群或改掉已经装好的网络，练习里不要执行：

- `kubeadm reset`
- `kubectl delete node`
- `kubectl drain`
- 去掉 master 的 `control-plane` 污点
- 修改 `/etc/kubernetes/manifests/` 里的静态 Pod
- 修改 Pod 网段、Service 网段、Flannel、ingress-nginx、local-path 的清单

`drain` 会把节点上的业务 Pod 赶走。本集群的 CoreDNS、metrics-server、ingress-nginx、local-path 是单副本，落在某一台 worker 上。drain 那台，这些组件会一起被赶走。节点维护在练习 6 里用 `cordon` 体会，不执行 `drain`。

## 某一节失败时

先翻练习 15 的症状表。常用的是：

```bash
kubectl -n labNN describe pod
kubectl -n labNN get events --sort-by=.lastTimestamp
kubectl -n labNN logs POD名
kubectl -n labNN logs POD名 --previous
```

`ImagePullBackOff` 时按 [MANUAL.md](MANUAL.md) 第 5 节检查 containerd 代理。然后仍执行本节清理，镜像通了再重做。

## 练习 0：看清现在的集群

本节只读。

```bash
kubectl get nodes -o wide
kubectl describe node k8s-master | grep Taints
kubectl get ns -o name | sort
kubectl get ns -o name | sort > /root/ns-before-course.txt
kubectl get pods -A -o wide
kubectl get storageclass
kubectl top nodes
```

你应该看到：

- 三个节点都是 `Ready`。`INTERNAL-IP` 分别是 `192.168.100.10`、`.11`、`.12`
- master 的 Taints 含有 `node-role.kubernetes.io/control-plane:NoSchedule`
- `local-path` 带 `(default)`
- `kube-system`、`kube-flannel`、`ingress-nginx`、`local-path-storage`、`headlamp` 里的 Pod 是 `Running`
- `kubectl top nodes` 三行都有数字。刚重启过 metrics-server 时先等一分钟。暂时没有数字也不挡住练习 1

`/root/ns-before-course.txt` 留到全文做完再对照。

想一想：master 是 Ready，为什么后面的业务 Pod 仍不会调度上去？

## 练习 1：控制面，以及一次 apply 怎么跑完

命名空间 `lab01`。这一节把手工安装时留下的进程和后面的对象接上。系统组件只读，实验对象只放在 `lab01`。

### 这一节在练什么

三台机器上都有两个 systemd 服务：`kubelet` 和 `containerd`。它们不是 Pod。`containerd` 负责拉镜像、起容器。`kubelet` 向 API 汇报这台机器，并按 Pod 清单调用 containerd。

控制面四个进程跑在 master 上，而且本身就是 Pod。kubeadm 把它们的清单放在 `/etc/kubernetes/manifests/`。kubelet 监视这个目录，API 还没起来时也能把它们拉起来。这种 Pod 叫静态 Pod。你不对该目录做 `kubectl apply`。

| 组件 | 跑在哪 | 干什么 |
| --- | --- | --- |
| kube-apiserver | master 上的静态 Pod | 所有 kubectl 和控制器的入口。校验、鉴权，并把对象写进 etcd |
| etcd | master 上的静态 Pod | 集群的数据。对象存在这里 |
| kube-scheduler | master 上的静态 Pod | 给还没有节点的 Pod 选一台机器，写回 `spec.nodeName` |
| kube-controller-manager | master 上的静态 Pod | 一组装控制器。Deployment、ReplicaSet、Endpoints、Job 都由它里面的控制器去贴近期望 |
| kubelet | 三台都有，systemd | 在本机把该跑的 Pod 交给 containerd，并把状态报回 API |
| containerd | 三台都有，systemd | 真正拉镜像、起容器 |
| kube-proxy | 三台都有，DaemonSet | 按 Service 和 Endpoints 在本机做转发 |
| Flannel | 三台都有，DaemonSet，命名空间 `kube-flannel` | 给 Pod 分配 `10.244.` 的地址，用 VXLAN 把三台的 Pod 网打通 |
| CoreDNS | 某一个 worker 上的 Deployment | 把服务名解析成 ClusterIP |

一次 `kubectl apply` 经过这些步骤：

```mermaid
flowchart TD
  user[kubectl_apply]
  api[kube-apiserver]
  etcd[etcd]
  ctrl[controller-manager]
  sched[scheduler]
  kubelet[目标节点的kubelet]
  cd[containerd]
  ep[Endpoints]
  user --> api
  api --> etcd
  ctrl -->|创建ReplicaSet和Pod| api
  sched -->|写上nodeName| api
  kubelet --> api
  kubelet --> cd
  kubelet -->|容器就绪| ep
```

1. kubectl 把 YAML 发给 kube-apiserver。
2. apiserver 校验通过后写入 etcd。
3. Deployment 控制器创建 ReplicaSet，ReplicaSet 控制器创建 Pod。这时 Pod 还没有节点。
4. scheduler 选中一台 worker，把节点名写回这只 Pod。
5. 那台机器的 kubelet 看到它，让 containerd 拉镜像、起容器。
6. 容器通过就绪检查后，Endpoints 控制器把 Pod IP 写进 Service 的后端。kube-proxy 据此转发。

Events 里能看见第 3 步之后的结果。写入 etcd 这一步不会出现在 Events 里。

### 操作

先看静态 Pod 和本机服务。只读：

```bash
ls /etc/kubernetes/manifests
systemctl is-active kubelet containerd
kubectl -n kube-system get pods -o wide | grep -E 'kube-apiserver|etcd|kube-scheduler|kube-controller|coredns|kube-proxy|metrics-server'
kubectl -n kube-flannel get pods -o wide
crictl ps | head -n 15
```

`crictl` 若提示连不上运行时，改用：

```bash
crictl --runtime-endpoint unix:///run/containerd/containerd.sock ps | head -n 15
```

你应该看到：

- 清单目录里有 `kube-apiserver.yaml`、`etcd.yaml`、`kube-controller-manager.yaml`、`kube-scheduler.yaml`
- `kubelet` 和 `containerd` 都是 `active`
- 四个控制面 Pod 的名字以 `-k8s-master` 结尾，`NODE` 是 `k8s-master`
- `crictl ps` 里能看到 `kube-apiserver`、`etcd` 这些容器。它们由这台机器的 kubelet 拉起，同时在 API 里显示成 Pod

再提交一次 Deployment 加 Service，对照 Events。当前这个窗口执行：

```bash
cat >/root/lab01.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab01
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab01
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab01
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
EOF
kubectl apply -f /root/lab01.yaml
kubectl -n lab01 rollout status deployment/web --timeout=180s
kubectl -n lab01 get pods -o wide
kubectl -n lab01 get endpoints web
kubectl -n lab01 get events --sort-by=.lastTimestamp
```

最后一条按时间列出已经发生的事件。只有一个窗口时，看到这里即可。

要在提交的同时看事件往外冒，就在跑上面这段之前再开一个 SSH 登录 master。命名空间还没有时，`-w` 会因为找不到 `lab01` 直接退出，所以当前窗口先执行 `kubectl create namespace lab01`，第二个窗口再执行：

```bash
kubectl -n lab01 get events -w
```

然后回到当前窗口，从 `cat` 开始把整段跑完。看完后在第二个窗口按 `Ctrl-C`。

你应该看到：

- Events 里出现 ReplicaSet 创建 Pod（`SuccessfulCreate`）、`Scheduled`、镜像 `Pulling`/`Pulled`、容器 `Created`/`Started`
- Pod 的 `NODE` 是 `k8s-w1` 或 `k8s-w2`
- `endpoints web` 里有一个 `10.244.` 地址。这就是第 6 步

想一想：删掉 `/etc/kubernetes/manifests/kube-apiserver.yaml` 会发生什么？本节不要做这件事。

### 清理

```bash
kubectl delete namespace lab01 --wait=true --timeout=180s
rm -f /root/lab01.yaml
kubectl get namespace lab01
```

## 练习 2：一个 Pod

命名空间 `lab02`。清单 `/root/lab02.yaml`。

### 这一节在练什么

Pod 是调度和运行的单位。单独创建时没有控制器。删掉之后，集群不会再补一只。

清单是两段。前半段先建命名空间 `lab02`，后半段才是这只 Pod。`metadata.namespace` 写的就是前半段那个名字。

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: lab02
---
apiVersion: v1
kind: Pod
metadata:
  name: web
  namespace: lab02
  labels:
    app: web
spec:
  containers:
    - name: web
      image: docker.io/library/nginx:1.27
      ports:
        - containerPort: 80
```

| 字段 | 含义 |
| --- | --- |
| `metadata.name` | 这只 Pod 的名字。删掉后不会自动再出现 |
| `metadata.namespace` | 必须和文件前半段的 Namespace 一致 |
| `metadata.labels` | 以后 Service 靠它来选 |
| `spec.containers[].image` | 要跑的镜像 |
| `spec.containers[].ports[].containerPort` | 声明进程听哪个端口。流量要进来还得有 Service |
| `spec.restartPolicy` | 不写则是 `Always`。练习 8 里跑完就退出的那只要写成 `Never` |

### 操作

```bash
cat >/root/lab02.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab02
---
apiVersion: v1
kind: Pod
metadata:
  name: web
  namespace: lab02
  labels:
    app: web
spec:
  containers:
    - name: web
      image: docker.io/library/nginx:1.27
      ports:
        - containerPort: 80
EOF
kubectl apply -f /root/lab02.yaml
kubectl -n lab02 get pod web -o wide
kubectl -n lab02 exec web -- ls /usr/share/nginx/html
kubectl -n lab02 logs web
kubectl -n lab02 delete pod web
kubectl -n lab02 get pods
```

你应该看到：Pod 在 worker 上，IP 以 `10.244.` 开头；删掉之后是 `No resources found`。

想一想：这只 Pod 如果所在的 worker 关机，它会不会出现在另一台上？

### 清理

```bash
kubectl delete namespace lab02 --wait=true --timeout=180s
rm -f /root/lab02.yaml
kubectl get namespace lab02
```

## 练习 3：Deployment、副本和级联删除

命名空间 `lab03`。清单 `/root/lab03.yaml`。

### 这一节在练什么

Deployment 写下副本数和 Pod 模板。它创建的 ReplicaSet 维持个数。删掉 Pod，新的会补上，名字不同。删掉 Deployment，它名下的 ReplicaSet 和 Pod 会一起被删掉。删掉 ReplicaSet，Deployment 控制器会再创建一个。

`selector.matchLabels` 必须和模板里的 `labels` 一致。创建之后不要改选择器。

### 操作

```bash
cat >/root/lab03.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab03
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab03
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
EOF
kubectl apply -f /root/lab03.yaml
kubectl -n lab03 rollout status deployment/web --timeout=180s
kubectl -n lab03 get pods -o wide --show-labels
kubectl -n lab03 get replicaset
```

删掉 Pod，看谁把它补回来：

```bash
kubectl -n lab03 delete pod -l app=web
kubectl -n lab03 get events --sort-by=.lastTimestamp
kubectl -n lab03 rollout status deployment/web --timeout=180s
kubectl -n lab03 get pods -o wide
```

Events 里应有旧 Pod 的 `Killing`，以及 ReplicaSet 的 `SuccessfulCreate`。

改副本，再改回去：

```bash
kubectl -n lab03 scale deployment/web --replicas=2
kubectl -n lab03 rollout status deployment/web --timeout=180s
kubectl -n lab03 get pods -o wide
kubectl -n lab03 scale deployment/web --replicas=1
kubectl -n lab03 rollout status deployment/web --timeout=180s
```

删掉 ReplicaSet，看 Deployment 是否再写一份：

```bash
kubectl -n lab03 delete rs -l app=web
kubectl -n lab03 get rs,pods
```

新的 ReplicaSet 和 Pod 会再出现。名字里的哈希可能和上一份不同。

最后删掉 Deployment 本身：

```bash
kubectl -n lab03 delete deployment web --wait=true
kubectl -n lab03 get deploy,rs,pods
```

`deploy`、`rs`、`pods` 都应是 `No resources found`。命名空间还在。这就是级联删除：Pod 的 `ownerReferences` 指向 ReplicaSet，ReplicaSet 再指向 Deployment。

你应该看到：

- Pod 名字形如 `web-` 加两段后缀，标签有 `app=web`
- 副本为 2 时有两只 `Running`，`NODE` 里没有 `k8s-master`
- 删掉 ReplicaSet 之后又出现新的 ReplicaSet
- 删掉 Deployment 之后，ReplicaSet 和 Pod 一起消失

想一想：只 `kubectl delete pod` 时 Deployment 为什么还在，Pod 却会回来？

### 清理

```bash
kubectl delete namespace lab03 --wait=true --timeout=180s
rm -f /root/lab03.yaml
kubectl get namespace lab03
```

## 练习 4：声明式，dry-run、diff、apply

命名空间 `lab04`。清单 `/root/lab04.yaml`。

### 这一节在练什么

`kubectl apply` 把文件里的期望写进集群。同一份文件再 apply 一次，集群已经符合期望时不会多出第二套对象。改文件再 apply，差异被补上。

`kubectl create ... --dry-run=client -o yaml` 只在本机生成 YAML，不访问 API。`kubectl diff` 比较文件和集群。有差异时退出码是 1，终端仍会打出差异。`kubectl get -o yaml` 里，`spec` 是期望，`status` 是现状，`metadata.managedFields` 记录最近是谁改过哪些字段。

### 操作

```bash
kubectl create namespace lab04
kubectl create deployment web -n lab04 --image=docker.io/library/nginx:1.27 --dry-run=client -o yaml > /root/lab04.yaml
cat /root/lab04.yaml
kubectl apply -f /root/lab04.yaml
kubectl -n lab04 rollout status deployment/web --timeout=180s
kubectl apply -f /root/lab04.yaml
kubectl -n lab04 get pods
```

第二次 apply 应显示 `unchanged`。Pod 仍然一只。

把文件里的 `replicas: 1` 改成 `replicas: 2`。可以用编辑器，也可以：

```bash
sed -i 's/replicas: 1/replicas: 2/' /root/lab04.yaml
kubectl diff -f /root/lab04.yaml || true
kubectl apply -f /root/lab04.yaml
kubectl -n lab04 rollout status deployment/web --timeout=180s
kubectl -n lab04 get pods
kubectl -n lab04 get deployment web -o yaml
```

在 `get -o yaml` 的输出里找这三处：

- `spec.replicas` 是 `2`
- `status.readyReplicas` 变成 `2` 之后也是 `2`。刚 apply 的几秒里可能还是 `1`
- `metadata.managedFields` 至少有一段 `manager: kubectl`

你应该看到：`diff` 里出现 replicas 从 1 到 2；apply 之后有两只 Pod。

想一想：为什么 `status` 不要抄回 YAML 再 apply？

### 清理

```bash
kubectl delete namespace lab04 --wait=true --timeout=180s
rm -f /root/lab04.yaml
kubectl get namespace lab04
```

## 练习 5：DaemonSet 和 master 污点

命名空间：`lab05`　清单：`/root/lab05.yaml`

**这一节在练什么**

DaemonSet 是一种控制器：你给它一份 Pod 模板，它会在每一个可调度的节点上各运行一个 Pod，适合每台机器都要跑一份的进程。本集群里的 kube-proxy 和 Flannel 就是用 DaemonSet 部署的。

它和 Deployment 的区别在于副本数。Deployment 用 `replicas` 字段指定一共几个 Pod；DaemonSet 没有这个字段，Pod 的数量等于当前可调度的节点数。新增节点时，控制器会自动补一个 Pod；节点被移除时，对应的 Pod 也随之删除。

这里的"可调度"要注意污点。`k8s-master` 带有污点 `node-role.kubernetes.io/control-plane:NoSchedule`，如果 Pod 没有声明对应的容忍（toleration），调度器就不会把它放到这台节点上。

本练习的清单没有写容忍，所以 `sleeper` 只会出现在 `k8s-w1` 和 `k8s-w2` 上。相比之下，kube-proxy 和 Flannel 的安装清单里写了这条容忍，因此它们在 master 上也有 Pod。

### 操作

```bash
cat >/root/lab05.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab05
---
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: sleeper
  namespace: lab05
spec:
  selector:
    matchLabels:
      app: sleeper
  template:
    metadata:
      labels:
        app: sleeper
    spec:
      containers:
        - name: sleeper
          image: docker.io/library/busybox:1.36
          command: ['sleep', '3600']
EOF
kubectl apply -f /root/lab05.yaml
kubectl -n lab05 rollout status daemonset/sleeper --timeout=180s
kubectl -n lab05 get pods -o wide
kubectl describe node k8s-master | grep Taints
kubectl describe node k8s-w1 | grep Taints
```

**预期结果**

- `get pods -o wide` 应该列出 2 个 Pod，分别在 `k8s-w1` 和 `k8s-w2` 上，`k8s-master` 上没有。
- `k8s-master` 的 Taints 一行应该能看到 `node-role.kubernetes.io/control-plane:NoSchedule`，这就是 master 上没有 Pod 的原因。
- `k8s-w1` 的 Taints 显示 `<none>`，说明 worker 没有污点，可以正常调度。`k8s-w2` 同理，这里没有单独检查。

**思考题**

如果现在新加入一台没有污点的 worker，需要再手工执行一次 `kubectl apply`，这台新节点上才会出现 `sleeper` 吗？

**清理**

删除整个命名空间（里面的 DaemonSet 和 Pod 会一起被删除），再删掉清单文件。最后一条命令用来确认命名空间已经不存在，应该提示 `NotFound`。

```bash
kubectl delete namespace lab05 --wait=true --timeout=180s
rm -f /root/lab05.yaml
kubectl get namespace lab05
```

## 练习 6：控制 Pod 去哪个节点

### 目标

学会用三种办法影响调度：

| 手段                            | 作用                                             |
| ----------------------------- | ---------------------------------------------- |
| **nodeSelector**              | Pod 只会去带指定标签的节点                                |
| **污点（taint）+ 容忍（toleration）** | 节点给自己打污点，拒绝没有对应容忍的新 Pod；**已经在跑的 Pod 不会被赶走**    |
| **cordon**                    | 把节点标记为不可调度，已有 Pod 继续跑，新 Pod 不再上来；`uncordon` 恢复 |

### 注意事项

- 命名空间为 `lab06`，同一个 `/root/lab06.yaml` 会被覆盖三次。
- 本节会临时改动节点：给 k8s-w1 加标签、cordon k8s-w1、给 k8s-w2 加污点。**这三处都会在最后清理时撤销，请一次做完，不要中途退出。**
- **不要执行** `kubectl drain`：它会把节点上的 Pod 全部赶走，本集群不做。（原文开头的具体原因请按原文补上。）

### 第 0 步：检查起点

bash

```bash
kubectl get nodes
```

要求：两台 worker（k8s-w1、k8s-w2）都是 `Ready`，且没有 `SchedulingDisabled`。  
如果已有 `SchedulingDisabled`，先执行文末"清理"里的 uncordon 再开始。

### 第 1 步：用标签把 Pod 固定到 k8s-w1

bash

```bash
kubectl label node k8s-w1 lab.k8s.local/slot=w1 --overwrite
cat >/root/lab06.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab06
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab06
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      nodeSelector:
        lab.k8s.local/slot: w1
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
EOF
kubectl apply -f /root/lab06.yaml
kubectl -n lab06 rollout status deployment/web --timeout=180s
kubectl -n lab06 get pods -o wide
```

**预期：** Pod 的 NODE 是 `k8s-w1`。

### 第 2 步：cordon k8s-w1，新 Pod 改去 k8s-w2

思路：先 cordon，再去掉 nodeSelector 重新部署，滚动更新出来的新 Pod 就只能去 k8s-w2。

bash

```bash
kubectl cordon k8s-w1
cat >/root/lab06.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab06
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab06
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
EOF
kubectl apply -f /root/lab06.yaml
kubectl -n lab06 rollout status deployment/web --timeout=180s
kubectl -n lab06 get pods -o wide
kubectl get nodes
```

**预期：**

- k8s-w1 状态里有 `SchedulingDisabled`
- 新 Pod 的 NODE 是 `k8s-w2`

看完马上恢复：

bash

```bash
kubectl uncordon k8s-w1
kubectl get nodes
```

**预期：** 所有节点都是 `Ready`，没有 `SchedulingDisabled`。

### 第 3 步：污点让 Pod 无法调度

先给 k8s-w2 打污点，再让 Deployment 用 `nodeSelector`（按主机名）指定只能去 k8s-w2，并且**先不写容忍**：

bash

```bash
kubectl taint node k8s-w2 lab.k8s.local/hold=yes:NoSchedule
cat >/root/lab06.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab06
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab06
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      nodeSelector:
        kubernetes.io/hostname: k8s-w2
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
EOF
kubectl apply -f /root/lab06.yaml
sleep 8
kubectl -n lab06 get pods -o wide
kubectl -n lab06 describe pod -l app=web | grep -A 3 Events
```

**预期：**

- 你会看到**两个 Pod**：第 2 步留下的旧 Pod 仍是 `Running`（污点不会赶走已有 Pod），新 Pod 是 `Pending`。
- 对 Pending 的那个 Pod，`describe` 的 Events 里有 `untolerated taint`，污点键是 `lab.k8s.local/hold`。

### 第 4 步：加上容忍，Pod 又能调度

用 patch 只添加 tolerations 这一段：

bash

```bash
kubectl -n lab06 patch deployment web --type='json' -p='[
  {"op":"add","path":"/spec/template/spec/tolerations","value":[{"key":"lab.k8s.local/hold","operator":"Equal","value":"yes","effect":"NoSchedule"}]}
]'
kubectl -n lab06 rollout status deployment/web --timeout=180s
kubectl -n lab06 get pods -o wide
```

**预期：** Pod 的 NODE 是 `k8s-w2`，状态 `Running`。

### 小结

- 标签 + nodeSelector：把 Pod 固定到指定节点
- cordon：新 Pod 不再上来，已有 Pod 不受影响
- 污点：没有容忍的新 Pod 会 Pending
- 加上容忍：又能调度到带污点的节点

**想一想：** 给节点打上 `NoSchedule` 污点后，这台节点上原来就在跑的 CoreDNS 会立刻消失吗？  
（答案：不会。NoSchedule 只拦新 Pod，不驱逐已有 Pod。）

### 清理（无论是否做完都要执行）

先恢复节点，再删命名空间：

bash

```bash
kubectl uncordon k8s-w1
kubectl uncordon k8s-w2
kubectl taint node k8s-w2 lab.k8s.local/hold=yes:NoSchedule- || true
kubectl label node k8s-w1 lab.k8s.local/slot- || true
kubectl get nodes
kubectl describe node k8s-w1 | grep Taints
kubectl describe node k8s-w2 | grep Taints
kubectl delete namespace lab06 --wait=true --timeout=180s
rm -f /root/lab06.yaml
```

**预期：** 两台 worker 的 Taints 都是 `<none>`，状态都是 `Ready`；`lab06` 命名空间已不存在（NotFound）。

## 练习 7：滚动更新、卡住和回滚

命名空间：`lab07`　清单文件：`/root/lab07.yaml`

### 这一节在练什么

**滚动更新**：修改 Deployment 的 Pod 模板（比如换镜像、改环境变量）后，Kubernetes 不会一下子把所有 Pod 都换掉，而是一只一只地换。

这一节的更新策略里有两个关键参数：

- `maxSurge: 1`：更新过程中，Pod 总数最多比期望副本数多 1 只。
- `maxUnavailable: 0`：不允许出现"不可用"的 Pod。也就是说，必须等新 Pod 就绪后，才会删除一只旧 Pod。

副本数是 3 时，更新过程中会短暂出现 4 只 Pod，全部完成后回到 3 只。

**更新卡住时会怎样**：如果新镜像拉不下来，新 Pod 一直不就绪，旧的 3 只就不会被删除，Service 的 Endpoints 里（Endpoints 就是 Service 当前转发流量的 Pod 地址列表）仍然是这 3 只旧 Pod，所以服务不受影响。

**回滚**：`kubectl rollout undo` 可以回到上一版的 Pod 模板。

**变更说明**：写在清单的 annotation `kubernetes.io/change-cause` 里，`rollout history` 会把它显示出来。

- 写在清单文件里：以后每次 `apply` 都会带上这一条。
- 用 `kubectl annotate` 写：属于事后补记，只改当前集群里的对象，不会写回文件。

想看某一版的具体模板，用 `rollout history --revision=N`。

**建议**：再开一个 SSH 窗口，执行 `kubectl -n lab07 get pods -w`，可以实时看到 Pod 的变化。只有一个窗口的话，更新过程中多执行几次 `kubectl -n lab07 get pods` 也行。

### 操作

#### 第 1 步：创建环境

bash

```bash
cat >/root/lab07.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab07
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab07
  annotations:
    kubernetes.io/change-cause: nginx 1.27
spec:
  replicas: 3
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxSurge: 1
      maxUnavailable: 0
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
          readinessProbe:
            httpGet:
              path: /
              port: 80
            initialDelaySeconds: 2
            periodSeconds: 5
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab07
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
EOF
kubectl apply -f /root/lab07.yaml
kubectl -n lab07 rollout status deployment/web --timeout=180s
kubectl -n lab07 get pods -o wide
kubectl -n lab07 get endpoints web
```

你应该看到：三只 Pod 都是 `READY 1/1`，Endpoints 里有三个 `10.244.` 开头的地址。

#### 第 2 步：正常滚动更新

给容器加一个环境变量 `VERSION=v2`。改环境变量也属于修改 Pod 模板，所以会触发滚动更新。

bash

```bash
kubectl -n lab07 set env deployment/web VERSION=v2
kubectl -n lab07 rollout status deployment/web --timeout=180s
kubectl -n lab07 get pods
kubectl -n lab07 rollout history deployment/web
```

如果第二个窗口开着 `-w`，你会看到：先短暂出现第 4 只新 Pod，等它就绪后，旧 Pod 才一只一只退出。

注意：`rollout history` 里这一版的 CHANGE-CAUSE 可能还是 `nginx 1.27`，因为我们没有为这次更新改说明。这是正常的，下一步会演示怎么补。

#### 第 3 步：故意用一个不存在的镜像，让更新卡住

先补记变更说明，再把镜像改成一个不存在的 tag：

bash

```bash
kubectl -n lab07 annotate deployment/web kubernetes.io/change-cause='nginx tag 9.9.9 does not exist' --overwrite
kubectl -n lab07 set image deployment/web web=docker.io/library/nginx:9.9.9
kubectl -n lab07 rollout status deployment/web --timeout=45s || echo 'rollout stuck'
kubectl -n lab07 get pods
kubectl -n lab07 get endpoints web
kubectl -n lab07 rollout history deployment/web
kubectl -n lab07 rollout history deployment/web --revision=2
```

你应该看到：

- 屏幕上打印出 `rollout stuck`（45 秒内没更新完）。
- Pod 列表里有 3 只 `READY 1/1` 的旧 Pod，还有新 Pod 是 `READY 0/1`，状态为 `ImagePullBackOff` 或 `ErrImagePull`。
- Endpoints 里仍然有地址，对应的是那 3 只还在就绪的旧 Pod。
- `rollout history --revision=2` 能看到那一版的 Pod 模板，包括当时的镜像。

#### 第 4 步：回滚

bash

```bash
kubectl -n lab07 rollout undo deployment/web
kubectl -n lab07 rollout status deployment/web --timeout=180s
kubectl -n lab07 get pods
kubectl -n lab07 rollout history deployment/web
```

回滚完成后，只剩下就绪的 Pod，镜像回到 `nginx:1.27`。用下面这条确认：

bash

```bash
kubectl -n lab07 get pod -l app=web -o jsonpath='{.items[0].spec.containers[0].image}'
echo
```

应该输出 `docker.io/library/nginx:1.27`。

### 想一想

如果 `maxUnavailable` 写成 3，坏镜像这次更新时，Endpoints 里还会剩下旧 Pod 吗？（本节不要修改这个值。）

### 清理

bash

```bash
kubectl delete namespace lab07 --wait=true --timeout=180s
rm -f /root/lab07.yaml
kubectl get namespace lab07
```

最后一条应该提示 `NotFound`，说明已经清理干净。

## 练习 8：Service 和 DNS

命名空间：`lab08`。另外建一个 `lab08b`，只用来演示从别的命名空间解析名字。

清单文件：`/root/lab08.yaml`、`/root/lab08-curl.yaml`、`/root/lab08b.yaml`

### 这一节在练什么

**为什么需要 Service**：Pod 的 IP 会随着重建而变化，不能直接拿来访问。Service 提供一个固定入口：

- 它有一个固定的虚拟 IP，叫 **ClusterIP**。
- 它有一个固定的 DNS 名字。
- 访问它时，请求会被转发给"标签匹配、并且已就绪"的 Pod。

**DNS 名字怎么写**：

- 同一命名空间里，直接写短名 `web`。
- 跨命名空间，写 `web.lab08`，或者写全名 `web.lab08.svc.cluster.local`。

**短名为什么能用**：Pod 里的 `/etc/resolv.conf` 会帮你补全名字。

- `search` 行里一般有 `<命名空间>.svc.cluster.local`，写 `web` 时系统会自动补成 `web.lab08.svc.cluster.local` 再去查。这个补全只补当前命名空间，所以短名只在自己的命名空间里好用。
- `nameserver` 指向 `kube-system` 里 Service `kube-dns` 的 ClusterIP，常见是 `10.96.0.10`，以你实际看到的为准。

**两个端口的区别**：`port` 是 Service 自己对外的端口，`targetPort` 是 Pod 容器里的端口。本节都写 80。

### 操作

#### 第 1 步：创建 Deployment 和 Service

bash

```bash
cat >/root/lab08.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab08
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab08
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab08
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
EOF
kubectl apply -f /root/lab08.yaml
kubectl -n lab08 rollout status deployment/web --timeout=180s
kubectl -n lab08 get svc web
kubectl -n lab08 get endpoints web
kubectl -n kube-system get svc kube-dns
```

这一步看三样东西：Service `web` 的 ClusterIP、它背后的 Pod 地址（Endpoints）、DNS 服务 `kube-dns` 的 ClusterIP。

#### 第 2 步：在同一命名空间里用短名访问，并查看 DNS 配置

我们起一只"跑完就退出"的临时 Pod（`restartPolicy: Never`），让它在集群内部访问 `web`，再做两次域名解析：

bash

```bash
cat >/root/lab08-curl.yaml <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: curl
  namespace: lab08
spec:
  restartPolicy: Never
  containers:
    - name: curl
      image: docker.io/library/busybox:1.36
      command: ['sh', '-c', 'wget -qO- http://web; echo; nslookup web; echo; nslookup web.lab08.svc.cluster.local']
EOF
kubectl apply -f /root/lab08-curl.yaml
kubectl -n lab08 wait --for=jsonpath='{.status.phase}'=Succeeded pod/curl --timeout=120s
kubectl -n lab08 logs curl
kubectl -n lab08 exec deploy/web -- cat /etc/resolv.conf
```

说明：

- `exec deploy/web` 会进入这个 Deployment 当前的那只 Pod。
- nginx 镜像里没有 `nslookup`，所以解析放在 busybox 里做。`resolv.conf` 的格式在两边是一样的，在 nginx Pod 里看也可以。

#### 第 3 步：跨命名空间解析

新建命名空间 `lab08b`，在里面做同样的解析。这次短名 `web` 会失败，因为它只会被补全成 `web.lab08b.svc.cluster.local`，而那里没有叫 `web` 的 Service。带上命名空间的全名则可以成功：

bash

```bash
cat >/root/lab08b.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab08b
---
apiVersion: v1
kind: Pod
metadata:
  name: curl
  namespace: lab08b
spec:
  restartPolicy: Never
  containers:
    - name: curl
      image: docker.io/library/busybox:1.36
      command: ['sh', '-c', 'nslookup web || true; echo ---; nslookup web.lab08.svc.cluster.local']
EOF
kubectl apply -f /root/lab08b.yaml
kubectl -n lab08b wait --for=jsonpath='{.status.phase}'=Succeeded pod/curl --timeout=120s
kubectl -n lab08b logs curl
```

命令里的 `|| true` 是为了让短名解析失败后，脚本还能继续往下执行。

### 你应该看到

- `get svc web`：`TYPE` 是 `ClusterIP`，地址以 `10.96.` 开头。
- `lab08` 里 curl 的日志：包含 `Welcome to nginx`，两次 `nslookup` 解析出的地址都是这个 ClusterIP。
- `resolv.conf`：`nameserver` 和 `kubectl -n kube-system get svc kube-dns` 看到的 ClusterIP 一致，`search` 行里有 `lab08.svc.cluster.local`。
- `lab08b` 里 curl 的日志：`---` 之前，短名 `web` 解析失败（通常是 `NXDOMAIN` 或 `can't find web`）；`---` 之后，全名解析成功，地址同样是那个 ClusterIP。

### 想一想

把 Service 的 `selector` 改成 `app: web2`，DNS 名字还在吗？`wget` 还会成功吗？（练习 15 会做这一步，本节不要改。）

### 清理

bash

```bash
kubectl delete namespace lab08 lab08b --wait=true --timeout=180s
rm -f /root/lab08.yaml /root/lab08-curl.yaml /root/lab08b.yaml
kubectl get namespace lab08 lab08b
```

最后一条应该对两个命名空间都提示 `NotFound`，说明已经清理干净。

## 练习 9：用 NodePort 从 Windows 访问

命名空间 `lab09`。清单 `/root/lab09.yaml`。

### 这一节在练什么

NodePort 在每台节点上开同一个高端口，kube-proxy 把这个端口转到 Service，再转到 Pod。Pod 只在一台 worker 上时，另外两台节点的同一端口也能打开。

和练习 8 相比，这里多了 `type: NodePort` 和 `nodePort: 30080`。端口范围是 `30000`–`32767`。先确认 `30080` 还空着。浏览器要用 hosts 时看文末附录，正文用 curl 判定。

### 操作

```bash
kubectl get svc -A | grep 30080 || echo '30080 is free'
```

有别的 Service 已经占用 `30080` 时，把清单和 curl 里的端口改成 `30081`。打印 `30080 is free` 就不用改。

```bash
cat >/root/lab09.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab09
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab09
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab09
spec:
  type: NodePort
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
      nodePort: 30080
EOF
kubectl apply -f /root/lab09.yaml
kubectl -n lab09 rollout status deployment/web --timeout=180s
kubectl -n lab09 get svc web
kubectl -n lab09 get pods -o wide
curl -fsS http://192.168.100.10:30080/ | head -n 5
curl -fsS http://192.168.100.11:30080/ | head -n 5
curl -fsS http://192.168.100.12:30080/ | head -n 5
```

你应该看到：`PORT(S)` 含有 `80:30080/TCP`；三条 curl 都有 `Welcome to nginx`；Pod 只在一台 worker 上。

想一想：NodePort 看不看 HTTP 的 Host 头？

### 清理

```bash
kubectl delete namespace lab09 --wait=true --timeout=180s
rm -f /root/lab09.yaml
kubectl get namespace lab09
curl -m 3 -sS -o /dev/null -w '%{http_code}\n' http://192.168.100.10:30080/ || echo 'port closed'
```

最后一条连接失败并打印 `port closed`。

## 练习 10：ConfigMap，环境变量和文件

命名空间 `lab10`。清单 `/root/lab10.yaml`。

### 这一节在练什么

ConfigMap 放配置文本。环境变量在容器启动时读入，改 ConfigMap 之后，正在跑的进程仍持有原来的值。挂成目录时，kubelet 会把文件同步进挂载点，进程下次去读文件才能看到新内容。这个同步大约一分钟，不是立刻。用 `subPath` 挂单个文件时不会跟着更新，本节挂整个目录。

### 操作

```bash
cat >/root/lab10.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab10
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: web-config
  namespace: lab10
data:
  message: hello-lab10
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab10
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/busybox:1.36
          env:
            - name: MESSAGE
              valueFrom:
                configMapKeyRef:
                  name: web-config
                  key: message
          command: ['sh', '-c', 'echo "$MESSAGE"; sleep 3600']
          volumeMounts:
            - name: msg
              mountPath: /etc/lab-message
      volumes:
        - name: msg
          configMap:
            name: web-config
EOF
kubectl apply -f /root/lab10.yaml
kubectl -n lab10 rollout status deployment/web --timeout=180s
POD=$(kubectl -n lab10 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab10 logs "$POD"
kubectl -n lab10 exec "$POD" -- cat /etc/lab-message/message
```

日志和文件都应是 `hello-lab10`。只改 ConfigMap：

```bash
kubectl -n lab10 patch configmap web-config --type merge -p '{"data":{"message":"hello-lab10-v2"}}'
kubectl -n lab10 exec "$POD" -- printenv MESSAGE
sleep 70
kubectl -n lab10 exec "$POD" -- cat /etc/lab-message/message
```

`printenv` 仍是 `hello-lab10`。70 秒后文件应是 `hello-lab10-v2`。若文件还是旧的，再等 30 秒读一次。然后重建 Pod，环境变量才会变：

```bash
kubectl -n lab10 rollout restart deployment/web
kubectl -n lab10 rollout status deployment/web --timeout=180s
POD=$(kubectl -n lab10 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab10 logs "$POD"
```

新日志是 `hello-lab10-v2`。

想一想：练习 12 把 `index.html` 挂进 nginx。改 ConfigMap 之后，要不要 `rollout restart` 才能在页面上看到新文件？

### 清理

```bash
kubectl delete namespace lab10 --wait=true --timeout=180s
rm -f /root/lab10.yaml
kubectl get namespace lab10
```

## 练习 11：Secret，环境变量和文件

命名空间 `lab11`。清单 `/root/lab11.yaml`。本节只使用假口令 `lab-only`。

### 这一节在练什么

Secret 用来把口令交给 Pod，这样口令不用写进 Deployment 的字面量。清单里用 `stringData` 写明文，API 存成 `data` 里的 base64。base64 只是编码，能读到这个对象的账号可以还原原文。

消费方式和 ConfigMap 相同：`secretKeyRef` 变成环境变量，或者挂成文件。挂成文件时，文件名就是键名。

### 操作

```bash
cat >/root/lab11.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab11
---
apiVersion: v1
kind: Secret
metadata:
  name: web-secret
  namespace: lab11
type: Opaque
stringData:
  password: lab-only
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab11
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/busybox:1.36
          env:
            - name: PASSWORD
              valueFrom:
                secretKeyRef:
                  name: web-secret
                  key: password
          command: ['sh', '-c', 'echo "$PASSWORD"; sleep 3600']
          volumeMounts:
            - name: pw
              mountPath: /etc/lab-secret
              readOnly: true
      volumes:
        - name: pw
          secret:
            secretName: web-secret
EOF
kubectl apply -f /root/lab11.yaml
kubectl -n lab11 rollout status deployment/web --timeout=180s
kubectl -n lab11 get secret web-secret -o jsonpath='{.data.password}'
echo
kubectl -n lab11 get secret web-secret -o jsonpath='{.data.password}' | base64 -d
echo
POD=$(kubectl -n lab11 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab11 logs "$POD"
kubectl -n lab11 exec "$POD" -- cat /etc/lab-secret/password
echo
```

你应该看到：第一条 jsonpath 是 base64；`base64 -d`、日志、文件内容都是 `lab-only`。

想一想：把 `stringData` 写进 git 仓库，和把 base64 写进仓库，哪一份别人都读得出来？两份都读得出来。真实口令不要进清单。

### 清理

```bash
kubectl delete namespace lab11 --wait=true --timeout=180s
rm -f /root/lab11.yaml
kubectl get namespace lab11
```

## 练习 12：用已经装好的 Ingress 按域名转发

命名空间 `lab12`。清单 `/root/lab12.yaml`。

### 这一节在练什么

Ingress 描述哪个 Host、哪条路径交给哪个 Service。真正听端口的是 `ingress-nginx` 里的控制器，它的 Service 类型是 NodePort。本节不安装第二套入口。

两个网站各有一个 Deployment、一个 ConfigMap 和一个 ClusterIP Service：

- `shop.lab.local` → `shop`
- `blog.lab.local` → `blog`

正文用 `curl -H Host` 判定。要在 Windows 浏览器里看，改 hosts 的步骤在文末附录，做完删掉那两行。

Ingress 的 `ADDRESS` 列在这种 NodePort 装法里经常是空的。访问时用控制器的 NodePort。

### 操作

```bash
cat >/root/lab12.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab12
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: shop-html
  namespace: lab12
data:
  index.html: |
    shop-ok
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: blog-html
  namespace: lab12
data:
  index.html: |
    blog-ok
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: shop
  namespace: lab12
spec:
  replicas: 1
  selector:
    matchLabels:
      app: shop
  template:
    metadata:
      labels:
        app: shop
    spec:
      containers:
        - name: shop
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
          volumeMounts:
            - name: html
              mountPath: /usr/share/nginx/html
      volumes:
        - name: html
          configMap:
            name: shop-html
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: blog
  namespace: lab12
spec:
  replicas: 1
  selector:
    matchLabels:
      app: blog
  template:
    metadata:
      labels:
        app: blog
    spec:
      containers:
        - name: blog
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
          volumeMounts:
            - name: html
              mountPath: /usr/share/nginx/html
      volumes:
        - name: html
          configMap:
            name: blog-html
---
apiVersion: v1
kind: Service
metadata:
  name: shop
  namespace: lab12
spec:
  selector:
    app: shop
  ports:
    - name: http
      port: 80
      targetPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: blog
  namespace: lab12
spec:
  selector:
    app: blog
  ports:
    - name: http
      port: 80
      targetPort: 80
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: sites
  namespace: lab12
spec:
  ingressClassName: nginx
  rules:
    - host: shop.lab.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: shop
                port:
                  number: 80
    - host: blog.lab.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: blog
                port:
                  number: 80
EOF
kubectl apply -f /root/lab12.yaml
kubectl -n lab12 rollout status deployment/shop --timeout=180s
kubectl -n lab12 rollout status deployment/blog --timeout=180s
kubectl -n lab12 get ingress sites
```

`apply` 若在 Ingress 上报 webhook 错误，等十几秒再 apply 一次。

```bash
NP=$(kubectl -n ingress-nginx get svc ingress-nginx-controller -o jsonpath='{.spec.ports[?(@.name=="http")].nodePort}')
echo "$NP"
curl -fsS -H 'Host: shop.lab.local' "http://192.168.100.10:${NP}/"
curl -fsS -H 'Host: blog.lab.local' "http://192.168.100.10:${NP}/"
curl -fsS -H 'Host: shop.lab.local' "http://192.168.100.11:${NP}/"
curl -fsS -H 'Host: blog.lab.local' "http://192.168.100.12:${NP}/"
```

你应该看到：`shop.lab.local` 的正文是 `shop-ok`，`blog.lab.local` 是 `blog-ok`。三台节点都能通，因为流量进的是每台节点上的 ingress-nginx NodePort。

想一想：两个网站共用控制器的一个 NodePort。如果改成练习 9 那种做法，要为它们各开一个 NodePort 吗？

### 清理

```bash
kubectl delete namespace lab12 --wait=true --timeout=180s
rm -f /root/lab12.yaml
kubectl get namespace lab12
kubectl -n ingress-nginx get pods
```

`lab12` 为 `NotFound`。`ingress-nginx` 里的控制器仍是 `Running`。若改过 Windows hosts，按附录删掉那两行。

## 练习 13：就绪探针和存活探针

命名空间 `lab13`。清单只贴一份 `/root/lab13.yaml`。后面的变化用 `kubectl patch` 改 Deployment 模板里的字段，模板一变就会滚动出新 Pod。

### 这一节在练什么

`Running` 表示容器进程还在。`READY` 为 `1/1` 才表示就绪探针通过，Service 才会把地址写进 Endpoints。

存活探针失败时，kubelet 重启容器，`RESTARTS` 增加。

nginx 对 `/` 返回 200，对不存在的路径返回 404。探针把 404 当成失败。

### 操作

清单里的就绪探针指向一个不存在的路径。存活探针先检查 `/`，并留出时间，避免这一步就重启。

```bash
cat >/root/lab13.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab13
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab13
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
          readinessProbe:
            httpGet:
              path: /not-ready
              port: 80
            initialDelaySeconds: 2
            periodSeconds: 5
            failureThreshold: 2
          livenessProbe:
            httpGet:
              path: /
              port: 80
            initialDelaySeconds: 60
            periodSeconds: 10
            failureThreshold: 3
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab13
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
EOF
kubectl apply -f /root/lab13.yaml
sleep 15
kubectl -n lab13 get pods
kubectl -n lab13 get endpoints web
```

`READY` 应是 `0/1`，`STATUS` 仍是 `Running`。Endpoints 那一行在，地址列是空的。

把两个探针都改成 `/`：

```bash
kubectl -n lab13 patch deployment web --type='json' -p='[
  {"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/path","value":"/"},
  {"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/initialDelaySeconds","value":5}
]'
kubectl -n lab13 rollout status deployment/web --timeout=180s
kubectl -n lab13 get pods
kubectl -n lab13 get endpoints web
```

`READY` 应是 `1/1`，Endpoints 里有 Pod IP。

再把存活探针指到不存在的路径：

```bash
kubectl -n lab13 patch deployment web --type='json' -p='[
  {"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/httpGet/path","value":"/not-alive"},
  {"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/initialDelaySeconds","value":3},
  {"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/periodSeconds","value":5},
  {"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/failureThreshold","value":1}
]'
kubectl -n lab13 rollout status deployment/web --timeout=180s
sleep 20
kubectl -n lab13 get pods
```

`RESTARTS` 至少是 1。`describe pod` 的 Events 里能看到探针失败的路径。

看完把存活探针改回 `/`，让它停在正常状态，然后清理：

```bash
kubectl -n lab13 patch deployment web --type='json' -p='[
  {"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/httpGet/path","value":"/"}
]'
```

想一想：就绪探针失败时，进程会被 kubelet 重启吗？

### 清理

```bash
kubectl delete namespace lab13 --wait=true --timeout=180s
rm -f /root/lab13.yaml
kubectl get namespace lab13
```

## 练习 14：requests、limits、QoS 和 OOM

命名空间 `lab14`。清单先是 `/root/lab14.yaml`，后面会覆盖成两份别的 Deployment。

### 这一节在练什么

`requests` 是调度时向节点申报的用量。`limits` 是这只容器最多能用到的 CPU 和内存。`kubectl top` 看的是实际用量，和 requests 的数字不是同一个值。

`describe pod` 里的 `QoS Class` 由这两栏推导：

- `Guaranteed`：每个容器的 cpu、memory 都写了，并且 request 和 limit 相等
- `Burstable`：写了 request 或 limit，但够不上 Guaranteed
- `BestEffort`：cpu 和 memory 都没写

request 大于任何节点的可分配内存时，Pod 停在 `Pending`，Events 里是 `Insufficient memory`。内存 limit 小于进程实际占用时，容器被杀掉，状态原因是 `OOMKilled`，然后按重启策略再拉起，`RESTARTS` 增加。节点本身有 cgroup 限制，这一下打在容器上。

本节的 nginx 数字很小，只为了先看清 QoS。后面两份才会真正失败。

### 操作

```bash
cat >/root/lab14.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab14
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab14
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          resources:
            requests:
              cpu: 50m
              memory: 32Mi
            limits:
              cpu: 200m
              memory: 128Mi
EOF
kubectl apply -f /root/lab14.yaml
kubectl -n lab14 rollout status deployment/web --timeout=180s
kubectl -n lab14 describe pod -l app=web | grep -E 'Limits|Requests|QoS Class|cpu:|memory:'
kubectl -n lab14 top pod
```

`QoS Class` 是 `Burstable`。`50m` 是 0.05 个 CPU，`32Mi` 是 32 兆字节。`top` 若暂时没有数据，等一分钟再看。

再放一只要 100Gi 内存的 Pod。两台 worker 各 4G，master 有污点而且也没有 100Gi，所以它排不上去：

```bash
cat >/root/lab14-big.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: too-big
  namespace: lab14
spec:
  replicas: 1
  selector:
    matchLabels:
      app: too-big
  template:
    metadata:
      labels:
        app: too-big
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          resources:
            requests:
              cpu: 50m
              memory: 100Gi
            limits:
              cpu: 50m
              memory: 100Gi
EOF
kubectl apply -f /root/lab14-big.yaml
sleep 8
kubectl -n lab14 get pods -l app=too-big
kubectl -n lab14 describe pod -l app=too-big | grep -E 'Insufficient|Warning'
```

`STATUS` 是 `Pending`，原因里有 `Insufficient memory`。看完就删掉这一个 Deployment，留下前面的 `web`：

```bash
kubectl -n lab14 delete deployment too-big
```

最后用一只会不停拼字符串的容器去撞 32Mi 的上限：

```bash
cat >/root/lab14-oom.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: oom
  namespace: lab14
spec:
  replicas: 1
  selector:
    matchLabels:
      app: oom
  template:
    metadata:
      labels:
        app: oom
    spec:
      containers:
        - name: oom
          image: docker.io/library/busybox:1.36
          command: ['sh', '-c', 's=x; while true; do s=$s$s; done']
          resources:
            requests:
              memory: 16Mi
            limits:
              memory: 32Mi
EOF
kubectl apply -f /root/lab14-oom.yaml
sleep 20
kubectl -n lab14 get pods -l app=oom
kubectl -n lab14 describe pod -l app=oom | grep -E 'OOMKilled|Reason|Exit Code|Limits|QoS'
```

你应该看到：`RESTARTS` 至少是 1，描述里有 `OOMKilled`。这只 Pod 的 QoS 仍是 `Burstable`，因为只写了 memory，而且 request 和 limit 不相等。

想一想：把这只 oom 容器的 memory request 和 limit 都写成 `32Mi`，并且补上相等的 cpu request 和 limit，QoS 会变成哪一档？

### 清理

```bash
kubectl delete namespace lab14 --wait=true --timeout=180s
rm -f /root/lab14.yaml /root/lab14-big.yaml /root/lab14-oom.yaml
kubectl get namespace lab14
```

## 练习 15：按症状排错

命名空间 `lab15`。同一份 `/root/lab15.yaml` 会覆盖三次。每次先看症状，再改文件。

### 这一节在练什么

前面各节都收在预期结果上。这一节故意写错，练习「先看哪条命令」。做完对照下面这张表。

| 症状 | 先执行 | 常见原因 |
| --- | --- | --- |
| `ImagePullBackOff`、`ErrImagePull` | `describe pod`，看 Events | 镜像名或标签不存在；节点拉镜像失败时再看 containerd 代理 |
| `CrashLoopBackOff` | `logs`，再 `logs --previous` | 进程一启动就退出。`--previous` 是上一次容器的日志 |
| `Pending` | `describe pod` | 资源不够、污点、nodeSelector 没有节点、PVC 还没绑定 |
| `Running` 但 `READY 0/1` | `describe pod`，`get endpoints` | 就绪探针没过。练习 13 |
| Service 有 ClusterIP，Endpoints 为空 | `get endpoints`，对照 Pod 标签和 `selector` | 选择器差一个字，或没有就绪的 Pod |
| `OOMKilled` | `describe pod`，看 Last State | 内存 limit 小于进程需要的量。练习 14 |

### 操作

镜像标签不存在：

```bash
cat >/root/lab15.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab15
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab15
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27-no-such-tag
          ports:
            - containerPort: 80
EOF
kubectl apply -f /root/lab15.yaml
sleep 15
kubectl -n lab15 get pods
kubectl -n lab15 describe pod -l app=web | grep -A 8 Events
```

状态里含有 `ImagePullBackOff` 或 `ErrImagePull`。Events 里能看到拉取失败的镜像名。

换成存在的镜像，并加上一个选不中 Pod 的 Service：

```bash
cat >/root/lab15.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab15
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab15
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab15
spec:
  selector:
    app: web2
  ports:
    - name: http
      port: 80
      targetPort: 80
EOF
kubectl apply -f /root/lab15.yaml
kubectl -n lab15 rollout status deployment/web --timeout=180s
kubectl -n lab15 get pods --show-labels
kubectl -n lab15 get endpoints web
```

Pod 是 `Running`，标签是 `app=web`。Endpoints 的地址列为空，因为 Service 在找 `app: web2`。

把选择器改回 `app: web` 再 apply 同一结构。只改 Service 这一段也可以用 patch：

```bash
kubectl -n lab15 patch service web --type merge -p '{"spec":{"selector":{"app":"web"}}}'
kubectl -n lab15 get endpoints web
```

地址列出现 Pod IP。

最后把命令写成一启动就失败：

```bash
kubectl -n lab15 patch deployment web --type='json' -p='[
  {"op":"add","path":"/spec/template/spec/containers/0/command","value":["sh","-c","echo boom; exit 1"]}
]'
sleep 25
kubectl -n lab15 get pods
POD=$(kubectl -n lab15 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab15 logs "$POD" --previous
```

`RESTARTS` 至少是 1，状态含有 `CrashLoopBackOff`。`--previous` 的日志是 `boom`。当前这次容器可能已经又退出了，所以看上一份日志。

你应该看到：三种症状和表上的命令对得上；选择器改回之后 Endpoints 恢复。

想一想：CrashLoopBackOff 和练习 14 的 OOMKilled，`RESTARTS` 都会增加。用哪一条命令把两者分开？

### 清理

```bash
kubectl delete namespace lab15 --wait=true --timeout=180s
rm -f /root/lab15.yaml
kubectl get namespace lab15
```

## 练习 16：PVC，以及 local-path 的局限

命名空间 `lab16`。清单 `/root/lab16.yaml`。

### 这一节在练什么

容器自己的文件系统随 Pod 一起消失。PVC 向 StorageClass 要一块盘。本集群的默认类是 `local-path`：在 Pod 被调度到的那台 worker 上建一个目录，再挂进容器。

`volumeBindingMode` 是 `WaitForFirstConsumer`。还没有 Pod 使用时，PVC 保持 `Pending`。Pod 调度成功后变成 `Bound`。

`ReadWriteOnce` 表示这块盘同时只挂给一个节点。新 Pod 会被调度回这块盘所在的那台 worker，所以文件还在。这也是 local-path 的可用性边界：目录在某一台机器的磁盘上，那台 worker 停了，别的节点看不到这块盘，Pod 起不来。NFS、云厂商的网盘、Ceph 这类存储可以被别的节点挂载，Pod 才能换机器。本集群没有这些，练习不安装。

### 操作

```bash
cat >/root/lab16.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab16
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: nginx-html
  namespace: lab16
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: local-path
  resources:
    requests:
      storage: 50Mi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab16
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      initContainers:
        - name: seed
          image: docker.io/library/busybox:1.36
          command: ['sh', '-c', 'if [ ! -f /html/index.html ]; then echo lab16-ok > /html/index.html; fi']
          volumeMounts:
            - name: html
              mountPath: /html
      containers:
        - name: web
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
EOF
kubectl apply -f /root/lab16.yaml
kubectl -n lab16 rollout status deployment/web --timeout=180s
kubectl -n lab16 get pvc,pod -o wide
kubectl get pv
```

刚 apply 的几秒里 PVC 可以是 `Pending`。Pod 变成 `Running` 后应为 `Bound`。

```bash
POD=$(kubectl -n lab16 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
NODE=$(kubectl -n lab16 get pod "$POD" -o jsonpath='{.spec.nodeName}')
echo "$POD on $NODE"
kubectl -n lab16 exec "$POD" -- sh -c 'echo second >> /usr/share/nginx/html/index.html'
kubectl -n lab16 exec "$POD" -- sh -c 'echo temp-data > /tmp/gone.txt'
kubectl -n lab16 delete pod -l app=web
kubectl -n lab16 rollout status deployment/web --timeout=180s
POD=$(kubectl -n lab16 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab16 get pod "$POD" -o wide
kubectl -n lab16 exec "$POD" -- cat /usr/share/nginx/html/index.html
kubectl -n lab16 exec "$POD" -- cat /tmp/gone.txt || echo 'tmp gone'
```

你应该看到：

- PVC `Bound`，`STORAGECLASS` 是 `local-path`
- `kubectl get pv` 有一条，`CLAIM` 是 `lab16/nginx-html`
- 新 Pod 的 `NODE` 仍是删掉之前那台 worker
- `index.html` 仍有 `lab16-ok` 和 `second`
- `/tmp/gone.txt` 不在了

initContainer 只在文件不存在时写入 `lab16-ok`，所以重建不会把 `second` 盖掉。

想一想：把副本改成 2，第二只 Pod 能不能挂上同一块 local-path？

### 清理

删掉命名空间时 PVC 会跟着删除。local-path 的回收策略是 Delete，对应的 PV 和那台 worker 上的目录也应一起去掉。

```bash
kubectl delete namespace lab16 --wait=true --timeout=180s
rm -f /root/lab16.yaml
kubectl get namespace lab16
kubectl get pv -o custom-columns=NAME:.metadata.name,CLAIM:.spec.claimRef.namespace,STATUS:.status.phase
```

`CLAIM` 列里没有 `lab16`。若两分钟后仍有一条，只删这一条，名字换成上一条打出来的 `NAME`：

```bash
kubectl delete pv 这一条的NAME
```

不要删除 `CLAIM` 属于其他命名空间的 PV。

## 练习 17：Job

命名空间 `lab17`。清单 `/root/lab17.yaml`。

### 这一节在练什么

Job 用来跑会结束的任务。容器正常退出后，Pod 变成 `Succeeded` 并留下来，方便看日志。`restartPolicy: Never` 表示失败时不在同一只容器里原地死循环，而是按 Job 的规则再起 Pod。`backoffLimit: 2` 是失败后最多再试的次数。

Deployment 的容器要一直运行，所以前面用 `sleep` 把进程留住。

### 操作

```bash
cat >/root/lab17.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab17
---
apiVersion: batch/v1
kind: Job
metadata:
  name: hello
  namespace: lab17
spec:
  backoffLimit: 2
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: hello
          image: docker.io/library/busybox:1.36
          command: ['sh', '-c', 'echo job-ok; sleep 2']
EOF
kubectl apply -f /root/lab17.yaml
kubectl -n lab17 wait --for=condition=complete job/hello --timeout=120s
kubectl -n lab17 get job,pods
kubectl -n lab17 logs job/hello
```

你应该看到：`COMPLETIONS` 是 `1/1`，Pod 是 `Completed`，日志是 `job-ok`。

想一想：把命令改成 `exit 1`，最多会出现几只失败的 Pod？

### 清理

```bash
kubectl delete namespace lab17 --wait=true --timeout=180s
rm -f /root/lab17.yaml
kubectl get namespace lab17
```

## 练习 18：CronJob

命名空间 `lab18`。清单 `/root/lab18.yaml`。

### 这一节在练什么

CronJob 按日程创建 Job。`schedule` 用五个字段：分、时、日、月、周。`* * * * *` 表示每分钟一次。`concurrencyPolicy: Forbid` 表示上一轮还没完时不开始下一轮。本节看它成功一次就删掉，避免每分钟留一个 Job。

### 操作

```bash
cat >/root/lab18.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab18
---
apiVersion: batch/v1
kind: CronJob
metadata:
  name: tick
  namespace: lab18
spec:
  schedule: "* * * * *"
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 2
  jobTemplate:
    spec:
      template:
        spec:
          restartPolicy: Never
          containers:
            - name: tick
              image: docker.io/library/busybox:1.36
              command: ['sh', '-c', 'date; echo cron-ok']
EOF
kubectl apply -f /root/lab18.yaml
sleep 70
kubectl -n lab18 get cronjob,job,pods
POD=$(kubectl -n lab18 get pods -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab18 logs "$POD"
```

CronJob 要等到下一分钟才会创建 Job。70 秒够用。若 `get job` 还是空的，再等 30 秒，然后重新取 `POD` 并看日志。你应该看到至少一只 `Completed` 的 Pod，日志里有 `cron-ok`。

想一想：清理若忘了做，这个 CronJob 会以什么频率继续创建 Pod？

### 清理

```bash
kubectl delete namespace lab18 --wait=true --timeout=180s
rm -f /root/lab18.yaml
kubectl get namespace lab18
```

## 练习 19：StatefulSet 和 Headless Service

命名空间 `lab19`。清单 `/root/lab19.yaml`。

### 这一节在练什么

Deployment 的 Pod 名字带随机后缀，彼此可以互换。需要稳定身份时用 StatefulSet：Pod 叫 `web-0`、`web-1`，按序号启动；每个序号有自己的 PVC。删掉 `web-0` 再补上，名字仍是 `web-0`，盘还是原来那一块。

Headless Service 把 `clusterIP` 写成 `None`。DNS 不再给一个虚拟 IP，而是把名字解析成各只 Pod 的 IP。`web-0.web.lab19.svc.cluster.local` 只指向序号 0。

本集群的盘仍是 local-path。`web-0` 和 `web-1` 各有一块盘，各自钉在自己被调度到的那台 worker 上。这和练习 16 是同一条局限。有状态服务若要换节点还能带着数据走，需要别的存储，本节不安装。

### 操作

```bash
cat >/root/lab19.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab19
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab19
spec:
  clusterIP: None
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: web
  namespace: lab19
spec:
  serviceName: web
  replicas: 2
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/busybox:1.36
          command: ['sh', '-c', 'if [ ! -f /data/who ]; then echo "$HOSTNAME" > /data/who; fi; sleep 3600']
          volumeMounts:
            - name: data
              mountPath: /data
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        accessModes:
          - ReadWriteOnce
        storageClassName: local-path
        resources:
          requests:
            storage: 50Mi
EOF
kubectl apply -f /root/lab19.yaml
kubectl -n lab19 rollout status statefulset/web --timeout=180s
kubectl -n lab19 get pods,pvc -o wide
kubectl -n lab19 exec web-0 -- nslookup web.lab19.svc.cluster.local
kubectl -n lab19 exec web-0 -- nslookup web-0.web.lab19.svc.cluster.local
kubectl -n lab19 exec web-0 -- cat /data/who
```

`nslookup web.lab19...` 应列出两只 Pod 的 IP。`web-0.web...` 只列出 `web-0` 的 IP。`/data/who` 的内容是 `web-0`。容器只在文件不存在时写这一行，所以后面追加的内容不会被启动命令盖掉。

删掉 `web-0` 之前先追加一行，等它回到同名再读：

```bash
kubectl -n lab19 exec web-0 -- sh -c 'echo kept >> /data/who'
NODE=$(kubectl -n lab19 get pod web-0 -o jsonpath='{.spec.nodeName}')
echo "$NODE"
kubectl -n lab19 delete pod web-0
kubectl -n lab19 rollout status statefulset/web --timeout=180s
kubectl -n lab19 get pod web-0 -o wide
kubectl -n lab19 exec web-0 -- cat /data/who
```

你应该看到：Pod 名字仍是 `web-0`，`NODE` 仍是删掉之前那台，文件里有 `web-0` 和 `kept` 两行。

想一想：若用 Deployment 加一个共用的 PVC，两只副本在 local-path 上为什么摆不开？

### 清理

```bash
kubectl delete namespace lab19 --wait=true --timeout=180s
rm -f /root/lab19.yaml
kubectl get namespace lab19
kubectl get pv -o custom-columns=NAME:.metadata.name,CLAIM:.spec.claimRef.namespace,STATUS:.status.phase
```

`CLAIM` 列里没有 `lab19`。若仍有，只删除 `CLAIM` 为 `lab19` 的那几条 PV。

## 练习 20：按 CPU 扩容

命名空间 `lab20`。清单 `/root/lab20.yaml`。

### 这一节在练什么

HorizontalPodAutoscaler 看资源用量，改 Deployment 的副本数。用量来自已经装好的 metrics-server。容器必须写 cpu request，利用率按「实际 CPU / request」计算。

本节的进程是一个空转循环，limit 是 `200m`，request 是 `50m`。跑满之后利用率大约是 400%，目标写成 50% 时，副本会往上加，直到 `maxReplicas: 3`。扩容要一两分钟，中间 `TARGETS` 可能先显示 `<unknown>`。

做完一定清理。这只循环会占住 worker 上的 CPU。

### 操作

```bash
cat >/root/lab20.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab20
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: burn
  namespace: lab20
spec:
  replicas: 1
  selector:
    matchLabels:
      app: burn
  template:
    metadata:
      labels:
        app: burn
    spec:
      containers:
        - name: burn
          image: docker.io/library/busybox:1.36
          command: ['sh', '-c', 'while true; do :; done']
          resources:
            requests:
              cpu: 50m
            limits:
              cpu: 200m
---
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: burn
  namespace: lab20
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: burn
  minReplicas: 1
  maxReplicas: 3
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 50
EOF
kubectl apply -f /root/lab20.yaml
kubectl -n lab20 rollout status deployment/burn --timeout=180s
sleep 60
kubectl -n lab20 top pod
kubectl -n lab20 get hpa burn
```

若 `top` 或 HPA 的 `TARGETS` 仍是 unknown，再等一分钟执行一次 `get hpa`。用量上来之后：

```bash
kubectl -n lab20 get hpa burn -w
```

看到 `REPLICAS` 变成 2 或 3 就 `Ctrl-C`。最长再等两分钟。然后确认 Deployment 的副本已经被改掉：

```bash
kubectl -n lab20 get deploy burn
kubectl -n lab20 get pods -o wide
```

你应该看到：`TARGETS` 里实际利用率高于 `50%`；副本数大于 1，并且不超过 3。

想一想：去掉容器的 cpu request，只留 limit，HPA 还能算出利用率吗？

### 清理

```bash
kubectl delete namespace lab20 --wait=true --timeout=180s
rm -f /root/lab20.yaml
kubectl get namespace lab20
kubectl top nodes
```

## 练习 21：kubeconfig、ServiceAccount 和 RBAC

命名空间 `lab21`。清单 `/root/lab21.yaml`。

### 这一节在练什么

`kubectl` 能操作集群，是因为 `/root/.kube/config` 里有三块：`clusters`（API 地址和证书）、`users`（谁在访问）、`contexts`（把哪一个集群和哪一个用户配在一起）。当前用的是 `current-context`。kubeadm 给 root 的这份配置是客户端证书，用户落在 `system:masters` 这一组里，所以现在的 kubectl 什么都能做。本节只看结构，不切换 context，也不把证书打出来。

ServiceAccount 是给 Pod 或程序用的身份。Role 写下「在这个命名空间里可以对哪些资源做什么」。RoleBinding 把 Role 交给一个 ServiceAccount。

Headlamp 网页里粘贴的令牌，是命名空间 `headlamp` 中 ServiceAccount `headlamp-admin` 的令牌。那个账号绑了 `cluster-admin`。本节做一个只能列出 Pod 的账号，用来看见权限是分开的。令牌十分钟过期，不要抄进笔记。

### 操作

```bash
kubectl config view --minify -o jsonpath='{.current-context}{"\n"}{.contexts[0].context.cluster}{"\n"}{.contexts[0].context.user}{"\n"}{.clusters[0].cluster.server}{"\n"}'
kubectl auth can-i delete pods -A
```

第一组输出是当前 context、集群名、用户名、API 地址。`can-i delete pods` 对现在这个管理员是 `yes`。

```bash
cat >/root/lab21.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab21
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: reader
  namespace: lab21
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: pod-reader
  namespace: lab21
rules:
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: read-pods
  namespace: lab21
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: pod-reader
subjects:
  - kind: ServiceAccount
    name: reader
    namespace: lab21
---
apiVersion: v1
kind: Pod
metadata:
  name: web
  namespace: lab21
spec:
  containers:
    - name: web
      image: docker.io/library/nginx:1.27
EOF
kubectl apply -f /root/lab21.yaml
kubectl -n lab21 wait --for=condition=Ready pod/web --timeout=180s
kubectl auth can-i list pods -n lab21 --as=system:serviceaccount:lab21:reader
kubectl auth can-i delete pods -n lab21 --as=system:serviceaccount:lab21:reader
TOKEN=$(kubectl -n lab21 create token reader --duration=10m)
kubectl --token="$TOKEN" -n lab21 get pods
kubectl --token="$TOKEN" -n lab21 delete pod web || echo 'reader cannot delete'
unset TOKEN
```

你应该看到：

- `--as` 下列出 Pod 是 `yes`，删除 Pod 是 `no`
- 带令牌的 `get pods` 能看到 `web`
- `delete pod` 被拒绝，并打印 `reader cannot delete`。Pod `web` 还在

想一想：Headlamp 用的 `headlamp-admin` 如果只绑了本节这种 Role，网页里还能不能列出别的命名空间？

### 清理

```bash
kubectl delete namespace lab21 --wait=true --timeout=180s
rm -f /root/lab21.yaml
kubectl get namespace lab21
```

## 练习 22：NetworkPolicy 写了也不会生效

命名空间 `lab22`。清单 `/root/lab22.yaml`。

### 这一节在练什么

NetworkPolicy 描述哪些 Pod 之间可以通。API 接受这份对象，真正丢包的是 CNI。本集群的 CNI 是 Flannel，它负责地址和 VXLAN，不实现 NetworkPolicy。所以下面会写出一条「拒绝所有进入」的策略，然后看到 wget 仍然成功。

要让策略生效，需要换成会实现它的网络，例如 Calico 或 Cilium。那是另一套安装，本节不换。

### 操作

```bash
cat >/root/lab22.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab22
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab22
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab22
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-ingress
  namespace: lab22
spec:
  podSelector: {}
  policyTypes:
    - Ingress
EOF
kubectl apply -f /root/lab22.yaml
kubectl -n lab22 rollout status deployment/web --timeout=180s
kubectl -n lab22 get networkpolicy
kubectl -n lab22 run curl --restart=Never --image=docker.io/library/busybox:1.36 --command -- wget -qO- http://web
kubectl -n lab22 wait --for=jsonpath='{.status.phase}'=Succeeded pod/curl --timeout=120s
kubectl -n lab22 logs curl
```

你应该看到：NetworkPolicy 对象在；wget 的日志里仍有 `Welcome to nginx`。策略被存下来了，Flannel 没有按它丢包。

想一想：对象在 `get networkpolicy` 里看得到，能不能据此认为集群已经把流量拦住了？

### 清理

```bash
kubectl delete namespace lab22 --wait=true --timeout=180s
rm -f /root/lab22.yaml
kubectl get namespace lab22
```

## 练习 23：拼成一个能访问的网站

命名空间 `lab23`。清单 `/root/lab23.yaml`。

### 这一节在练什么

把前面的对象放进同一次发布：ConfigMap 提供页面，Deployment 维持 2 个带探针和资源申报的副本，ClusterIP Service 作为稳定入口，Ingress 借用已经装好的 ingress-nginx。

这一节不用 PVC。local-path 一次只挂在一台节点上，两个副本要能分开调度，页面就放在 ConfigMap 里。

验收用 `curl -H Host`。浏览器 hosts 在附录。另外练习三件日常会用的命令：`kubectl get all` 一次列出本节的工作负载，`describe ingress` 看规则落到哪个 Service，`port-forward` 从 master 的本机端口临时接到 Service。port-forward 跟着这条命令活着，命令结束隧道就没了，它不是给外面用的稳定入口。

### 操作

```bash
cat >/root/lab23.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab23
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: web-html
  namespace: lab23
data:
  index.html: |
    lab23-ok
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab23
spec:
  replicas: 2
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
          resources:
            requests:
              cpu: 50m
              memory: 32Mi
            limits:
              cpu: 200m
              memory: 128Mi
          readinessProbe:
            httpGet:
              path: /
              port: 80
            initialDelaySeconds: 2
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /
              port: 80
            initialDelaySeconds: 5
            periodSeconds: 10
          volumeMounts:
            - name: html
              mountPath: /usr/share/nginx/html
      volumes:
        - name: html
          configMap:
            name: web-html
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab23
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: web
  namespace: lab23
spec:
  ingressClassName: nginx
  rules:
    - host: app.lab.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: web
                port:
                  number: 80
EOF
kubectl apply -f /root/lab23.yaml
kubectl -n lab23 rollout status deployment/web --timeout=180s
kubectl -n lab23 get all
kubectl -n lab23 describe ingress web
kubectl -n lab23 get endpoints web
kubectl -n lab23 top pod
```

`get all` 里能看到 Deployment、ReplicaSet、Pod、Service。Ingress 不属于 `all` 这组默认资源，所以要单独 `get ingress` 或 `describe`。`describe` 的 Rules 里，Host `app.lab.local` 的后端是 Service `web:80`。

`top` 若暂时没有数据，等一分钟，不挡住下面的访问。

从 master 本机临时转发。这条命令会占住终端，所以放到后台，curl 完再停掉：

```bash
kubectl -n lab23 port-forward --address 127.0.0.1 svc/web 18080:80 >/tmp/lab23-pf.log 2>&1 &
PF=$!
sleep 2
curl -fsS http://127.0.0.1:18080/
kill "$PF"
wait "$PF" 2>/dev/null || true
```

正文应是 `lab23-ok`。Windows 浏览器访问不到 master 的 `127.0.0.1`。给浏览器用的仍是 Ingress。

```bash
NP=$(kubectl -n ingress-nginx get svc ingress-nginx-controller -o jsonpath='{.spec.ports[?(@.name=="http")].nodePort}')
echo "$NP"
curl -fsS -H 'Host: app.lab.local' "http://192.168.100.10:${NP}/"
curl -fsS -H 'Host: app.lab.local' "http://192.168.100.11:${NP}/"
curl -fsS -H 'Host: app.lab.local' "http://192.168.100.12:${NP}/"
```

你应该看到：

- 两只 Pod 都是 `Running`，`READY` 为 `1/1`，`NODE` 里没有 `k8s-master`
- `endpoints web` 里有两个 `10.244.` 地址
- port-forward 和三次 curl 的正文都是 `lab23-ok`

想一想：port-forward 接到 `svc/web` 时，两次 curl 是否可能进到不同的 Pod？页面正文相同，怎样确认后面有两只？

### 清理

若改过 hosts，先按附录删掉 `app.lab.local`。

```bash
kubectl delete namespace lab23 --wait=true --timeout=180s
rm -f /root/lab23.yaml /tmp/lab23-pf.log
kubectl get namespace lab23
```

## 全部练习做完之后

```bash
kubectl get ns -o name | sort > /root/ns-after-course.txt
diff /root/ns-before-course.txt /root/ns-after-course.txt
kubectl get pods -A | grep -E 'lab[0-9]' || echo 'no lab pods'
kubectl -n default get pods
kubectl get nodes
kubectl describe node k8s-w1 | grep Taints
kubectl describe node k8s-w2 | grep Taints
kubectl get pv -o custom-columns=NAME:.metadata.name,CLAIM:.spec.claimRef.namespace,STATUS:.status.phase
rm -f /root/ns-before-course.txt /root/ns-after-course.txt /root/lab*.yaml
kubectl -n headlamp get pods
kubectl -n ingress-nginx get pods
```

对照结果：

- `diff` 无输出。若出现 `> namespace/lab` 开头的行，回到对应一节执行删除
- `no lab pods`
- `default` 里是 `No resources found`
- 三个节点仍是 `Ready`，两台 worker 的 Taints 是 `<none>`，没有 `SchedulingDisabled`
- PV 的 `CLAIM` 列里没有 `lab16` 或 `lab19`
- `headlamp` 和 `ingress-nginx` 的 Pod 仍是 `Running`

`diff` 里若出现 `< namespace/...`，表示练习前就有的命名空间被删了。按 [MANUAL.md](MANUAL.md) 把对应组件装回去。本文的清理只删除 `lab01` 到 `lab23`，以及练习 8 的 `lab08b`。

`/root/headlamp.yaml`、`/root/demo-nginx.yaml`、kubeconfig、`/root/join.sh` 不在 `lab*.yaml` 里，会留下来。

## 知识地图

| 对象或机制 | 它解决的问题 | 本文 | 文档 |
| --- | --- | --- | --- |
| kube-apiserver、etcd、scheduler、controller-manager | 把期望存下来并推向现状 | 练习 1 | [Kubernetes components](https://kubernetes.io/docs/concepts/overview/components/) |
| kubelet、containerd | 在节点上把容器跑起来 | 练习 1 | [Pods](https://kubernetes.io/docs/concepts/workloads/pods/) |
| Pod | 最小的运行单位 | 练习 2 | [Pods](https://kubernetes.io/docs/concepts/workloads/pods/) |
| Deployment、ReplicaSet | 维持个数、滚动、回滚 | 练习 3、7 | [Deployments](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/) |
| DaemonSet | 每台符合条件的节点一只 | 练习 5 | [DaemonSet](https://kubernetes.io/docs/concepts/workloads/controllers/daemonset/) |
| nodeSelector、污点、cordon | 决定 Pod 落在哪 | 练习 6 | [Assigning Pods to Nodes](https://kubernetes.io/docs/concepts/scheduling-eviction/assign-pod-node/) |
| Service、Endpoints | 稳定入口和当前后端 | 练习 8、9 | [Service](https://kubernetes.io/docs/concepts/services-networking/service/) |
| DNS | 用名字找到 Service 和 Pod | 练习 8、19 | [DNS for Services and Pods](https://kubernetes.io/docs/concepts/services-networking/dns-pod-service/) |
| Ingress | 按 Host 和路径转发 HTTP | 练习 12、23 | [Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/) |
| ConfigMap、Secret | 配置和口令留在镜像外面 | 练习 10、11 | [ConfigMap](https://kubernetes.io/docs/concepts/configuration/configmap/)、[Secrets](https://kubernetes.io/docs/concepts/configuration/secret/) |
| 探针 | 进程在，不等于可以接流量 | 练习 13 | [Pod Lifecycle](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/) |
| requests、limits、QoS | 调度申报和运行上限 | 练习 14 | [Resource management](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/) |
| PVC、local-path | 文件比 Pod 活得久，以及被钉在一台机器上 | 练习 16 | [Persistent Volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/) |
| Job、CronJob | 跑完即止，以及按日程跑 | 练习 17、18 | [Job](https://kubernetes.io/docs/concepts/workloads/controllers/job/)、[CronJob](https://kubernetes.io/docs/concepts/workloads/controllers/cron-jobs/) |
| StatefulSet、Headless Service | 稳定的名字、序号和各自的盘 | 练习 19 | [StatefulSet](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/) |
| HPA | 按用量改副本数 | 练习 20 | [Horizontal Pod Autoscaling](https://kubernetes.io/docs/concepts/workloads/autoscaling/) |
| kubeconfig、ServiceAccount、RBAC | 谁可以调用 API | 练习 21 | [Using RBAC Authorization](https://kubernetes.io/docs/reference/access-authn-authz/rbac/) |
| NetworkPolicy | 期望中的网络隔离。Flannel 不执行它 | 练习 22 | [Network Policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/) |

## 综合挑战

不提供完整清单。用一个新的命名空间，例如 `lab-wp`，自己写一份 WordPress 加 MySQL。做完执行：

```bash
kubectl delete namespace lab-wp --wait=true --timeout=180s
```

要求：

- MySQL 的口令放 Secret，不要写进 Deployment 的字面量
- MySQL 用 PVC。写下来它会被 local-path 钉在哪一台 worker 上，那台停了数据库会怎样
- WordPress 用 Deployment 和 ClusterIP。若它也要持久化上传文件，单独一块 PVC，并接受它和数据库可能不在同一台机器上的后果
- 入口用已经装好的 ingress-nginx，Host 用 `wp.lab.local`，用 `curl -H Host` 验收。hosts 文件可改可不改
- 镜像要用 `docker.io/library/wordpress` 和 `docker.io/library/mysql` 的固定标签。第一次拉会走代理，可能要几分钟

写清单时对照知识地图，每一段都要说得清它在解决哪一个问题。做完这一套，再把同样的骨架用到 ruoyi-cloud 或 OpenIM：无状态服务用 Deployment，必须稳定身份的组件再考虑 StatefulSet，配置和口令分开，外面只走 Ingress。

## 命令速查

把 `labNN` 和名字换成当前练习的实际值。

```bash
kubectl get nodes -o wide
kubectl -n labNN get all
kubectl -n labNN get pods -o wide
kubectl -n labNN describe pod
kubectl -n labNN logs POD名
kubectl -n labNN logs POD名 --previous
kubectl -n labNN get svc,endpoints,ingress
kubectl -n labNN get events --sort-by=.lastTimestamp
kubectl -n labNN rollout status deployment/web
kubectl -n labNN rollout history deployment/web
kubectl -n labNN rollout history deployment/web --revision=1
kubectl -n labNN rollout undo deployment/web
kubectl -n labNN port-forward svc/web 18080:80
kubectl explain deployment.spec
kubectl -n labNN get deployment web -o yaml
kubectl create deployment web --image=docker.io/library/nginx:1.27 --dry-run=client -o yaml
kubectl diff -f /root/labNN.yaml || true
kubectl apply -f /root/labNN.yaml
kubectl auth can-i list pods -n labNN
kubectl top nodes
kubectl -n labNN top pod
kubectl delete namespace labNN --wait=true --timeout=180s
```

从标签找出 Pod 名字：

```bash
kubectl -n labNN get pod -l app=web -o jsonpath='{.items[0].metadata.name}'
```

ingress-nginx 的 HTTP 端口：

```bash
kubectl -n ingress-nginx get svc ingress-nginx-controller -o jsonpath='{.spec.ports[?(@.name=="http")].nodePort}'
echo
```

## 附录：要在浏览器里看域名时

练习 12 和练习 23 的 curl 已经足够判定完成。只有想在 Windows 浏览器里看页面时，才用管理员权限编辑 `C:\Windows\System32\drivers\etc\hosts`。

练习 12，端口换成当时打印的 `$NP`：

```text
192.168.100.10 shop.lab.local
192.168.100.10 blog.lab.local
```

打开 `http://shop.lab.local:端口/` 和 `http://blog.lab.local:端口/`。看完删掉这两行。

练习 23：

```text
192.168.100.10 app.lab.local
```

打开 `http://app.lab.local:端口/`。看完删掉这一行。综合挑战若用了 `wp.lab.local`，同样在看完之后删掉。

