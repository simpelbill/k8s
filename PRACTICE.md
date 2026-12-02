# 在现有集群上练习部署

集群已经装好，Headlamp 也可以打开。这份文档先说明这些对象各自负责什么、YAML 里的字段在写什么，再用集群练习「把一个服务跑起来、从外面访问、用完拆掉」。从只读查看开始，最后做一节把前面的对象拼在一起。

不重装集群，不改 [cluster.yaml](cluster.yaml)、[PLAN.md](PLAN.md)、[progress.yaml](progress.yaml)。安装步骤仍以 [MANUAL.md](MANUAL.md) 为准。

每一节都会新建自己的命名空间。做完就删掉整个命名空间，练习对象不会留在集群里，后面的节和 Headlamp 里看系统组件时也不会混在一起。

建议一天做 2 到 3 节。上一节清理完再开始下一节。某一节做到一半想停，先做完该节末尾的清理再退出。

## 命令在哪执行

在 Windows 上打开终端，先登录 master。后面的命令都在这台机器的 root 里执行。

```bash
ssh root@192.168.100.10
id -u
echo "$HOME"
```

`id -u` 是 `0`，`HOME` 是 `/root`。密码在 `cluster.yaml` 的 root 用户上，不要抄进这份文档。

`kubectl` 读的是 `/root/.kube/config`。用 `leo` 登录时先 `sudo -i` 进入 root，再执行下面的命令。停在 `/home/leo` 里时，`kubectl` 会找不到这个配置。

带 `cat > /root/labNN.yaml <<'EOF'` 的段落要整段粘贴。最后一行 `EOF` 顶格，前面没有空格。粘贴之后提示符回来，再粘下一段。这些命令是 master 上的 bash，不要在 Windows 的 PowerShell 里直接跑。

每条 `kubectl` 都带 `-n` 和本节的命名空间。不要执行 `kubectl config set-context` 去改默认命名空间。漏写 `-n` 时，对象会进 `default`。

## 这些对象是什么

练习里创建的都是 Kubernetes 的 API 对象。`kubectl apply` 把 YAML 交给 master 上的 API，控制面按文件里的 `spec` 去创建或修改，并把现状写进 `status`。文件里只写期望。

下面先把关系记下来。每一节的 YAML 就是按这个顺序往上加的：先有跑容器的 Pod，长期服务改由 Deployment 维持这些 Pod，再由 Service 给它们一个不变的入口。

| 名字 | 它负责什么 | 哪一节 |
| --- | --- | --- |
| Node | 一台虚拟机。本集群是 `k8s-master`、`k8s-w1`、`k8s-w2` | 练习 0 |
| Namespace | 一组对象的名字范围。同一种对象可以在不同命名空间里用同一个名字。删掉命名空间，里面的对象一起删掉 | 每一节 |
| Pod | 调度和运行容器的最小单位。同一只 Pod 里的容器共用一个 IP，也可以共用挂载的卷 | 练习 1 起 |
| ReplicaSet | 按标签维持指定个数的 Pod。由 Deployment 创建，练习里不手写 | 练习 2 会看到 |
| Deployment | 写下副本数和 Pod 模板，并负责换版本、回滚。长期运行的服务用它 | 练习 2 起 |
| DaemonSet | 在每台符合条件的节点上各放一只 Pod | 练习 3 |
| Service | 给一组 Pod 一个稳定的访问入口。Pod 重建后，入口仍指向新的 Pod | 练习 5、6 |
| Ingress | 按域名和路径把集群外的 HTTP 请求交给某个 Service。本集群用已经装好的 ingress-nginx | 练习 9、14 |
| ConfigMap | 配置文本，以环境变量或文件交给 Pod | 练习 7、9、14 |
| Secret | 口令、令牌这一类短文本。练习里只放假口令 | 练习 8 |
| PersistentVolumeClaim | 向集群要一块磁盘。本集群由 local-path 在某一台 worker 上建目录 | 练习 12 |
| Job | 跑完就结束的一次性任务 | 练习 13 |

### 有了容器，为什么先要 Pod

节点上的 containerd 负责真正把容器跑起来。Kubernetes 管理的最小单位是 Pod：放在一起调度的一组容器，加上它们共享的网络和存储。同一只 Pod 里的容器共用一个 IP，彼此用 `localhost` 加端口访问，也可以挂同一块卷。

常见情况是一只 Pod 里只有一个容器，这时可以把它看成带上调度、重启和探针信息的那一个容器。要多个副本时，起多只 Pod，每只是应用的一个实例。一只 Pod 里放多个容器，是因为这些进程要绑在一起：同时调度到同一台机器、共用网络和磁盘。练习 12 在主容器之前加了一个 init 容器：它和主容器挂同一块卷，先把页面文件写好，写完就退出，然后主容器才启动。

Pod 被调度到某一台节点之后就留在那里，直到它自己跑完、被删掉、因资源不够被赶走，或者节点故障。练习 1 故意只建一只 Pod：删掉之后列表是空的，没有控制器再补一只。

文档：[Pods](https://kubernetes.io/docs/concepts/workloads/pods/)。

### 有了 Pod，为什么还要 Deployment

长期运行的服务要的是「始终有 N 只这样的 Pod」。Deployment 把这件事写成期望状态，控制器一直把现状往这个状态上推。长期服务交给 Deployment。会退出的任务交给 Job，或者像练习 5 那样手写一只 `restartPolicy: Never` 的 Pod。练习 1 先手写 Pod，就是为了看见没有控制器时删掉就没了。

Deployment 里三块和 Pod 直接相关：

- `replicas`：要几只。
- `template`：新 Pod 长什么样。里面就是一份 Pod 的 `metadata` 和 `spec`。
- `selector`：哪些标签算它的 Pod。模板上的标签必须和选择器一致。

真正数 Pod 个数的是 ReplicaSet。Deployment 创建它，ReplicaSet 再用标签维持个数：少一只就按模板补，多了就停掉。练习里不写 ReplicaSet 这份文件。Deployment 比它多出来的是版本：改的是 Pod 模板时，Deployment 另建一个 ReplicaSet，新 Pod 逐步换上，旧的逐步停掉，`rollout undo` 可以回到上一版。副本个数用 `scale` 改。这是练习 2 和练习 4。

节点宕了，Deployment 会发现少了 Pod，再在其他节点上补。单独那只 Pod 没有控制器做这件事。

还有两种控制器，管的不是「固定 N 只」：

- DaemonSet 的目标是每台允许调度的节点一只。节点加入或离开时，Pod 跟着增减。本集群的 kube-proxy 和 Flannel 就是 DaemonSet。练习 3。文档：[DaemonSet](https://kubernetes.io/docs/concepts/workloads/controllers/daemonset/)。
- Job 用来跑会退出的任务。容器正常结束后，Pod 变成 `Succeeded` 并留下来，方便看日志。Deployment 里的容器要一直运行，所以前面的练习用 `sleep` 把进程留住。练习 13。文档：[Job](https://kubernetes.io/docs/concepts/workloads/controllers/job/)。

```mermaid
flowchart TB
  dep[Deployment]
  rs[ReplicaSet]
  pod[Pod]
  dep -->|副本数和Pod模板| rs
  rs -->|少了就按模板补| pod
```

文档：[Deployments](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/)、[ReplicaSet](https://kubernetes.io/docs/concepts/workloads/controllers/replicaset/)。

### 有了 Deployment，为什么还要 Service

每只 Pod 有自己的 IP，本集群里以 `10.244.` 开头，由 Flannel 分配。Deployment 重建 Pod 时，新 Pod 的名字和 IP 都和上一只不同。副本数大于 1 时，调用方还得自己在多只 Pod 之间挑选。

Service 用标签选出当前这组 Pod，自己持有一个不变的 ClusterIP，并在集群 DNS 里有一个名字。同一命名空间里用服务名就能访问，全名是 `<服务名>.<命名空间>.svc.cluster.local`，由 `kube-system` 里的 CoreDNS 解析。请求先到 Service，再由 kube-proxy 转到其中一只就绪的 Pod。Pod 换了，服务名和 ClusterIP 仍指向新的那一组。

Service 自己不跑容器。没有匹配标签的 Pod，或者 Pod 还没通过就绪探针时，它的端点是空的：名字还在，请求没有后端。`kubectl get endpoints` 看到的就是当前这张后端列表。

练习里用两种类型：

| type | 谁能访问 | 本集群里 |
| --- | --- | --- |
| ClusterIP | 集群内部的 Pod。不写 `type` 时就是这一种 | 练习 5、9、10、14。地址落在 `10.96.0.0/12` |
| NodePort | 每台节点的同一个高端口也能访问，范围 `30000`–`32767` | 练习 6 固定 `30080`。ingress-nginx 和 Headlamp 也是这种 |

LoadBalancer 要云厂商的负载均衡器来分配外部地址。这三台虚拟机没有那一层，练习不用它。

文档：[Service](https://kubernetes.io/docs/concepts/services-networking/service/)。

Service 按端口转发，不看 HTTP 的域名和路径。一个 NodePort 对应一个 Service。要按网址把请求分给不同的 Service，再加 Ingress：规则写 Host 和路径，后端写 Service 的名字和端口。只提交 Ingress 对象不会打开端口，必须有控制器去实现这些规则。本集群的控制器已经在 `ingress-nginx` 命名空间里，它的 Service 类型是 NodePort。练习 9 和 14 只在自己的命名空间里写规则。

Kubernetes 文档里 Ingress 这一组 API 已经冻结，新的入口对象是 [Gateway API](https://kubernetes.io/docs/concepts/services-networking/gateway/)。本集群装的是 ingress-nginx，练习仍写 Ingress，不另装一套入口。文档：[Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/)。

```mermaid
flowchart LR
  browser[Windows浏览器]
  node[节点_192.168.100.10到12]
  svc[Service_10.96.x.x]
  pod[Pod_10.244.x.x]
  browser -->|NodePort_或_Ingress的NodePort| node
  node --> svc
  svc -->|按标签转到就绪的Pod| pod
```

走 Ingress 时，节点上的 NodePort 先进入 ingress-nginx，控制器再按 Host 和路径转到后面那个 Service，最后才到 Pod。练习 5 的 ClusterIP 不出节点端口，只在集群内部用服务名访问。

请求进集群时经过三层地址：

| 地址 | 谁在用 | 本集群的网段 |
| --- | --- | --- |
| 节点 IP | Windows 浏览器、SSH | `192.168.100.10`、`.11`、`.12` |
| Service ClusterIP | 集群里的 Pod 互相访问 | `10.96.0.0/12` |
| Pod IP | 某一只 Pod | `10.244.0.0/16`，由 Flannel 分配 |

### 配置、口令和磁盘为什么单独放

镜像里放程序。会改的文案、口令、要留下来的文件分开写，换配置时不用重新做镜像。

- ConfigMap 放配置文本。Pod 用环境变量读某一个键，或把内容挂成文件。环境变量在容器启动时读入，改完 ConfigMap 后，要等 Pod 按新配置重建，进程里的值才会变。挂成文件时，kubelet 会把更新同步进挂载点，程序是否重新读取取决于它自己。练习 7 用环境变量，练习 9 把 `index.html` 挂进 nginx。文档：[ConfigMap](https://kubernetes.io/docs/concepts/configuration/configmap/)。
- Secret 放口令这一类短文本。清单里用 `stringData` 写明文，API 存成 `data` 里的 base64。base64 只是编码，能读到这个对象的账号可以还原原文。练习 8 只用假口令 `lab-only`。文档：[Secrets](https://kubernetes.io/docs/concepts/configuration/secret/)。
- 写在容器自己文件系统里的文件，随这只 Pod 一起消失。PersistentVolumeClaim 向 StorageClass 申请一块盘，Pod 再把它挂进来。本集群的默认类是 `local-path`：在 Pod 被调度到的那台 worker 上建一个目录。还没有 Pod 使用时，PVC 保持 `Pending`，这是 `WaitForFirstConsumer` 的正常现象。文档：[Persistent Volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/)。练习 12。

探针和资源限额写在容器下面，是 Pod 模板里的字段，不是单独的对象。`readinessProbe` 失败时，这只 Pod 不进入 Service 的端点，进程不因此重启。`livenessProbe` 失败时，kubelet 重启容器。`resources.requests` 是调度时向节点申报的用量，`resources.limits` 是这只容器最多能用到的 CPU 和内存。练习 10 和练习 11。文档：[Pod Lifecycle](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/)。

## 清单文件怎么读

每一节都先在 master 上写 `/root/labNN.yaml`，再 `kubectl apply -f`。集群里已经有同名对象时，`apply` 把差异补上；没有就创建。一份文件里可以写多个对象，对象之间用单独一行的 `---` 隔开。`EOF` 顶格，前面没有空格。

每个对象都是这四段：

| 字段 | 写什么 |
| --- | --- |
| `apiVersion` | 这种对象属于哪组 API。`Namespace`、`Pod`、`Service`、`ConfigMap`、`Secret`、`PersistentVolumeClaim` 用 `v1`。`Deployment`、`DaemonSet` 用 `apps/v1`。`Ingress` 用 `networking.k8s.io/v1`。`Job` 用 `batch/v1` |
| `kind` | 对象种类，例如 `Pod`、`Deployment` |
| `metadata` | 名字、命名空间、标签。同一种对象在同一个命名空间里不能重名 |
| `spec` | 希望它变成的样子。`status` 由集群填写，不写进文件 |

标签是贴在对象上的键值。控制器和 Service 靠选择器认人：Deployment 的 `selector` 必须和模板里的 `labels` 一致，Service 的 `selector` 必须和 Pod 上的标签一致。两边差一个字，Service 就选不中 Pod，端点是空的。

下面三份就是练习 1、2、5 要贴的形状。先把字段对上，后面的操作是把它们提交给集群，再看结果。后面几节在同一套结构上加字段。

### 每份文件开头的 Namespace

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: lab01
```

只有 `metadata.name`。练习按节使用 `lab01`、`lab02`……，做完删掉整个命名空间。对象上的 `metadata.namespace` 要和这里的名字一致。漏写时，对象会进 `default`。

### Pod 文件

练习 1 的 `/root/lab01.yaml` 后半段：

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: web
  namespace: lab01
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
| `metadata.name` | 这只 Pod 的名字。练习 1 里就叫 `web`。删掉之后，这个名字不会自动再出现 |
| `metadata.namespace` | 放进哪个命名空间 |
| `metadata.labels` | 贴在这只 Pod 上的标签。后面的 Service 靠它来选 |
| `spec.containers[].name` | 容器在这只 Pod 里的名字。`logs` 和 `exec` 用它区分。只有一个容器时，可以和 Pod 同名 |
| `spec.containers[].image` | 要跑的镜像 |
| `spec.containers[].ports[].containerPort` | 容器里的进程听哪个端口。这是声明，用来和 Service 对齐。流量要进来，还得有 Service 把请求转过来 |
| `spec.restartPolicy` | 练习 1 不写，默认是 `Always`，容器退出后 kubelet 会再拉起。练习 5 里那只跑完 `wget` 就退出的 Pod 写成 `Never` |

### Deployment 文件

练习 2 的 `/root/lab02.yaml` 后半段：

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab02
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
```

| 字段 | 含义 |
| --- | --- |
| `spec.replicas` | 要维持几只 Pod |
| `spec.selector.matchLabels` | 哪些标签算这个 Deployment 的 Pod。创建之后不要改这组标签 |
| `spec.template` | Pod 模板。里面的 `metadata` 和 `spec` 对应上面那份 Pod，不再写 `apiVersion` 和 `kind` |
| `spec.template.metadata.labels` | 创建出来的 Pod 会带上这些标签，必须和 `selector` 一致 |

应用之后，Pod 的名字由 Deployment 和 ReplicaSet 生成，形如 `web-` 再加两段后缀。后面的命令用 `-l app=web` 来找，不把 Pod 名字写死。

### Service 文件

练习 5 的 `/root/lab05.yaml` 最后一段。同一份文件里，它和 Deployment 用 `---` 连在一起：

```yaml
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab05
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
```

| 字段 | 含义 |
| --- | --- |
| `spec.selector` | 转到带这些标签的 Pod。要和 Deployment 模板里的 `labels` 一致 |
| `spec.ports[].port` | Service 自己的端口。集群里访问 `http://web` 用的就是它 |
| `spec.ports[].targetPort` | Pod 里容器实际听的端口，对应 `containerPort` |
| `spec.ports[].nodePort` | 只有 `type: NodePort` 时才写。练习 6 里是 `30080` |
| `spec.type` | 不写就是 `ClusterIP`。练习 6 写成 `NodePort` |

`port` 和 `targetPort` 在练习里都是 80，可以写成不同的数：调用方连 Service 的 `port`，kube-proxy 再转到容器的 `targetPort`。

### 后面几份文件多出来的字段

对象种类换掉时，先换 `apiVersion` 和 `kind`，选择器和模板的写法与 Deployment 相同。

- DaemonSet（练习 3）没有 `replicas`。控制器按节点铺 Pod，所以文件里看不到副本数。
- ConfigMap（练习 7）的 `data` 是键值文本。Deployment 里用 `env.valueFrom.configMapKeyRef` 读某一个键。练习 9 改用 `volumes` 和 `volumeMounts`，把 `index.html` 挂到 `/usr/share/nginx/html`。
- Secret（练习 8）用 `stringData` 写明文。读法换成 `secretKeyRef`。
- Ingress（练习 9）的 `spec.ingressClassName` 写 `nginx`，指已经装好的控制器。`spec.rules` 里每个 `host` 下面是路径，路径的 `backend.service` 写 Service 的名字和端口。
- PersistentVolumeClaim（练习 12）写 `accessModes`、`storageClassName` 和容量。Deployment 用 `volumes.persistentVolumeClaim.claimName` 把它挂进容器。
- Job（练习 13）写 `template`，并在模板里写 `restartPolicy: Never`。`backoffLimit` 是失败后最多再试的次数。

某一段字段拿不准时，在 master 上查说明，例如：

```bash
kubectl explain deployment.spec
kubectl explain service.spec.ports
kubectl explain pod.spec.containers
```

`k8s-master` 带有 `node-role.kubernetes.io/control-plane:NoSchedule` 污点。练习清单里不写容忍，Pod 只会调度到 `k8s-w1` 或 `k8s-w2`。master 留给控制面。

练习只用这两个镜像，和安装验收用的是同一套。标签是固定版本，节点上已有缓存时不会每次都拉：

- `docker.io/library/nginx:1.27`
- `docker.io/library/busybox:1.36`

第一次拉到某台 worker 时可能要等一两分钟。

## 这些命名空间全程不动

练习开始前先看一眼现有命名空间。下面这些是集群自己的，清理时不要删：

- `kube-system`：控制面、CoreDNS、kube-proxy、metrics-server
- `kube-flannel`：Flannel
- `kube-public`、`kube-node-lease`
- `ingress-nginx`：已经装好的入口，练习 9 和练习 14 会用它，不重新安装
- `local-path-storage`：默认 StorageClass `local-path`
- `headlamp`：网页控制台
- `default`：保持为空。命名空间本身也不删
- `demo`：如果还在，那是 [MANUAL.md](MANUAL.md) 第 8 节验收留下的，本教程不使用它

Headlamp 的地址以集群里的端口为准。令牌用部署 Headlamp 时生成的那一串，不要写进本文件。

```bash
kubectl -n headlamp get svc headlamp
```

`80:` 后面 `30000`–`32767` 的端口就是网页端口。Windows 浏览器打开 `http://192.168.100.10:这个端口/`。`.11` 和 `.12` 的同一端口也能开。

做练习时，在 Headlamp 里把命名空间选成当前的 `labNN`，对照命令行看到的 Pod、Service。清理之后，这个名字从命名空间列表里消失。

下面这些命令会拆集群或改掉已经装好的网络，练习里不要执行：

- `kubeadm reset`
- `kubectl delete node`
- 去掉 master 的污点
- 修改 Pod 网段、Service 网段、Flannel、ingress-nginx、local-path 的清单

## 某一节失败时

先看这一节的 Pod：

```bash
kubectl -n labNN describe pod
kubectl -n labNN get events --sort-by=.lastTimestamp
```

`Events` 里是 `ImagePullBackOff` 或 `ErrImagePull` 时，按 [MANUAL.md](MANUAL.md) 第 5 节检查 containerd 代理和 `hosts.toml`。然后仍执行本节的清理，把半成品删掉，镜像通了再重做这一节。

`STATUS` 是 `Pending` 时看 `describe` 里的调度原因。练习 Pod 应该落到 worker。PVC 在还没有 Pod 使用它之前保持 `Pending`，练习 12 会专门看这个现象。

## 练习 0：看清现在的集群

本节只读，不创建对象。

### 这一节在练什么

`kubectl` 问的是 master 上的 API。节点、系统 Pod、默认存储类都已经在跑。先把「练习前有哪些命名空间」记下来，最后一节用它对照有没有残留。

### 操作

```bash
kubectl get nodes -o wide
kubectl describe node k8s-master | grep Taints
kubectl get ns -o name | sort
kubectl get ns -o name | sort > /root/ns-before-labs.txt
kubectl get pods -A -o wide
kubectl get storageclass
kubectl top nodes
```

### 你应该看到

- 三个节点都是 `Ready`。`INTERNAL-IP` 分别是 `192.168.100.10`、`.11`、`.12`
- master 的 Taints 一行含有 `node-role.kubernetes.io/control-plane:NoSchedule`
- `storageclass` 里 `local-path` 带 `(default)`
- `kube-system`、`kube-flannel`、`ingress-nginx`、`local-path-storage`、`headlamp` 里的 Pod 是 `Running`
- `kubectl top nodes` 三行都有 CPU 和内存数字。刚重启过 metrics-server 时先等一分钟再执行。数字暂时没有也不挡住练习 1 到练习 10

`/root/ns-before-labs.txt` 留在 master 上，练习 14 结束时用来对照。中途不要删这个文件。

### 清理

本节没有新建对象。Headlamp 里应仍能看到三台节点。

## 练习 1：一个 Pod

命名空间 `lab01`。清单文件 `/root/lab01.yaml`。

### 这一节在练什么

Pod 是调度和运行的单位。单独创建一个 Pod 时，没有控制器看着它。删掉之后，集群不会再起一个。下面这份文件就是上面的「Pod 文件」，前面多一个 Namespace，用单独一行的 `---` 隔开。

### 操作

```bash
cat >/root/lab01.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab01
---
apiVersion: v1
kind: Pod
metadata:
  name: web
  namespace: lab01
  labels:
    app: web
spec:
  containers:
    - name: web
      image: docker.io/library/nginx:1.27
      ports:
        - containerPort: 80
EOF
kubectl apply -f /root/lab01.yaml
kubectl -n lab01 get pod web -o wide
```

第一行若是 `ContainerCreating`，隔几秒再执行一次 `get`，直到 `Running`。超过两分钟仍不是 `Running`，按上面的「某一节失败时」查看。

```bash
kubectl -n lab01 exec web -- ls /usr/share/nginx/html
kubectl -n lab01 logs web
kubectl -n lab01 delete pod web
kubectl -n lab01 get pods
```

### 你应该看到

- `get pod -o wide` 里 `NODE` 是 `k8s-w1` 或 `k8s-w2`，`IP` 以 `10.244.` 开头
- `ls` 能看到 `index.html`
- 删掉 `web` 之后，`get pods` 是 `No resources found`
- Headlamp 里选中 `lab01` 时，删之前能看到这个 Pod，删之后列表为空。命名空间还在

删掉 Pod 只是本节的实验。命名空间还在，下面的清理才是收尾。

### 清理

```bash
kubectl delete namespace lab01 --wait=true --timeout=180s
rm -f /root/lab01.yaml
kubectl get namespace lab01
```

最后一条提示 `NotFound`，这个练习就清完了。Headlamp 的命名空间列表里不再有 `lab01`。

## 练习 2：Deployment、副本和自愈

命名空间 `lab02`。清单文件 `/root/lab02.yaml`。

### 这一节在练什么

Deployment 声明「要有几个这样的 Pod」。真正的 Pod 由它创建的 ReplicaSet 维持。删掉 Pod，新的 Pod 会补上，名字和上一个不同。副本可以改。`replicas`、`selector`、`template` 见上面「Deployment 文件」。

### 操作

```bash
cat >/root/lab02.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab02
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab02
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
kubectl apply -f /root/lab02.yaml
kubectl -n lab02 rollout status deployment/web --timeout=180s
kubectl -n lab02 get pods -o wide --show-labels
kubectl -n lab02 get replicaset
```

`selector.matchLabels` 和模板里的 `labels` 都是 `app: web`。Deployment 靠这对标签认出自己的 Pod。

删掉当前这只 Pod，看它是否被补上：

```bash
kubectl -n lab02 delete pod -l app=web
kubectl -n lab02 rollout status deployment/web --timeout=180s
kubectl -n lab02 get pods -o wide
```

把副本改成 2，再改回 1：

```bash
kubectl -n lab02 scale deployment/web --replicas=2
kubectl -n lab02 rollout status deployment/web --timeout=180s
kubectl -n lab02 get pods -o wide
kubectl -n lab02 scale deployment/web --replicas=1
kubectl -n lab02 rollout status deployment/web --timeout=180s
kubectl -n lab02 get pods
```

### 你应该看到

- 第一次 `rollout status` 出现 `successfully rolled out`
- Pod 在 worker 上，标签有 `app=web`。名字形如 `web-` 再加两段后缀，不是练习 1 里固定的 `web`
- `replicaset` 有一条，`DESIRED` 和 `CURRENT` 在副本为 1 时都是 1
- 删掉 Pod 之后出现一只新 Pod，名字和被删的那只不同，状态回到 `Running`
- 副本为 2 时有两只 `Running` 的 Pod。两只在同一台 worker，或分别在 `k8s-w1` 和 `k8s-w2`，都正常。`NODE` 列里没有 `k8s-master`
- 缩回 1 之后只剩一只

Headlamp 里打开这个 Deployment，能看到副本数和它名下的 Pod。

### 清理

```bash
kubectl delete namespace lab02 --wait=true --timeout=180s
rm -f /root/lab02.yaml
kubectl get namespace lab02
```

`NotFound` 即清完。

## 练习 3：DaemonSet 和 master 污点

命名空间 `lab03`。清单文件 `/root/lab03.yaml`。

### 这一节在练什么

DaemonSet 按节点铺 Pod：每台允许调度的节点一只。master 有污点，清单里没有对应的容忍，所以 master 上不会出现这只练习 Pod。kube-proxy 和 Flannel 能上 master，是因为它们自己的清单写了容忍。

### 操作

```bash
cat >/root/lab03.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab03
---
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: sleeper
  namespace: lab03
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
kubectl apply -f /root/lab03.yaml
kubectl -n lab03 rollout status daemonset/sleeper --timeout=180s
kubectl -n lab03 get pods -o wide
kubectl describe node k8s-master | grep Taints
kubectl describe node k8s-w1 | grep Taints
```

### 你应该看到

- Pod 一共两只，`NODE` 分别是 `k8s-w1` 和 `k8s-w2`
- master 的 Taints 含有 `control-plane:NoSchedule`
- 两台 worker 的 Taints 是空的，输出是 `<none>`

`sleep 3600` 让容器在这一小时内保持运行。清理会直接删掉命名空间，不用等它睡完。

### 清理

```bash
kubectl delete namespace lab03 --wait=true --timeout=180s
rm -f /root/lab03.yaml
kubectl get namespace lab03
```

## 练习 4：滚动更新和回滚

命名空间 `lab04`。清单文件 `/root/lab04.yaml`。

### 这一节在练什么

改 Deployment 的 Pod 模板会触发一次滚动更新：起新 Pod，就绪后再撤旧 Pod。副本数是 1 时，更新过程中会短暂同时存在新旧两只，完成后只剩新的。`rollout undo` 回到上一版模板。

这里把版本号直接写在 Deployment 里。练习 7 再把这类文字挪到 ConfigMap。

### 操作

```bash
cat >/root/lab04.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab04
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab04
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
            - name: VERSION
              value: v1
          command: ['sh', '-c', 'echo "$VERSION"; sleep 3600']
EOF
kubectl apply -f /root/lab04.yaml
kubectl -n lab04 rollout status deployment/web --timeout=180s
POD=$(kubectl -n lab04 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
echo "$POD"
kubectl -n lab04 logs "$POD"
```

`POD=$(...)` 取出当前这只 Pod 的名字。Deployment 的 Pod 带随机后缀，所以用标签来查，而不是把名字写死。

改成 `v2` 并留下一条变更说明，再查历史：

```bash
kubectl -n lab04 annotate deployment/web kubernetes.io/change-cause='version v2'
kubectl -n lab04 set env deployment/web VERSION=v2
kubectl -n lab04 rollout status deployment/web --timeout=180s
kubectl -n lab04 rollout history deployment/web
POD=$(kubectl -n lab04 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab04 logs "$POD"
```

回到上一版：

```bash
kubectl -n lab04 rollout undo deployment/web
kubectl -n lab04 rollout status deployment/web --timeout=180s
kubectl -n lab04 rollout history deployment/web
POD=$(kubectl -n lab04 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab04 logs "$POD"
```

### 你应该看到

- 第一次日志是 `v1`
- `rollout history` 里较新的一条 `CHANGE-CAUSE` 是 `version v2`
- 更新完成后日志是 `v2`，Pod 名字和更新前不同
- `undo` 之后日志回到 `v1`

### 清理

```bash
kubectl delete namespace lab04 --wait=true --timeout=180s
rm -f /root/lab04.yaml
kubectl get namespace lab04
```

## 练习 5：集群内部的 Service

命名空间 `lab05`。清单文件 `/root/lab05.yaml`。

### 这一节在练什么

Pod IP 会变。Service 的 ClusterIP 和 DNS 名字保持不变，并把请求转到当前带匹配标签的 Pod。这个地址给集群内部使用。Windows 浏览器访问的是节点 IP，那是下一节的事。`selector` 和 `ports` 见上面「Service 文件」。这份清单不写 `type`，所以是 ClusterIP。

同一命名空间里的 Pod 可以用服务名 `web` 访问。全名是 `web.lab05.svc.cluster.local`。

### 操作

```bash
cat >/root/lab05.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab05
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab05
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
  namespace: lab05
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
EOF
kubectl apply -f /root/lab05.yaml
kubectl -n lab05 rollout status deployment/web --timeout=180s
kubectl -n lab05 get svc web
kubectl -n lab05 get endpoints web
```

`ENDPOINTS` 里应有一个 `10.244.` 开头的地址。这一列为空时，多半是 Service 的 `selector` 和 Pod 标签不一致，请求没有可转发的后端。

再起一个一次性 Pod，从集群内部打开这个服务名。它跑完 `wget` 就退出：

```bash
cat >/root/lab05-curl.yaml <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: curl
  namespace: lab05
spec:
  restartPolicy: Never
  containers:
    - name: curl
      image: docker.io/library/busybox:1.36
      command: ['wget', '-qO-', 'http://web']
EOF
kubectl apply -f /root/lab05-curl.yaml
kubectl -n lab05 wait --for=jsonpath='{.status.phase}'=Succeeded pod/curl --timeout=120s
kubectl -n lab05 logs curl
kubectl -n lab05 get pods
```

### 你应该看到

- `svc web` 的 `TYPE` 是 `ClusterIP`，`CLUSTER-IP` 以 `10.96.` 开头
- `logs curl` 的正文里有 `Welcome to nginx`
- `web` 这只 Pod 是 `Running`。`curl` 是 `Succeeded`，表示这只一次性 Pod 正常结束

`Succeeded` 会一直留着，方便再看日志。它不会像 Deployment 那样被拉起来重新跑。收尾时随命名空间一起删掉。

### 清理

```bash
kubectl delete namespace lab05 --wait=true --timeout=180s
rm -f /root/lab05.yaml /root/lab05-curl.yaml
kubectl get namespace lab05
```

## 练习 6：用 NodePort 从 Windows 访问

命名空间 `lab06`。清单文件 `/root/lab06.yaml`。

### 这一节在练什么

NodePort 在每台节点上开同一个高端口，由 kube-proxy 把这个端口的流量转到 Service，再转到 Pod。Pod 只跑在某一台 worker 上时，访问另外两台节点的同一端口也能打开页面。和练习 5 的 Service 相比，这里多了 `type: NodePort` 和 `nodePort: 30080`。

端口范围是 `30000`–`32767`。这里固定用 `30080`，方便记忆。Headlamp 和 ingress-nginx 已经各占了一个高端口，先确认 `30080` 还空着。

### 操作

```bash
kubectl get svc -A | grep 30080 || echo '30080 is free'
```

有输出并且能看到 `30080` 时，把下面清单里的 `nodePort: 30080` 改成 `30081`，后面的 URL 也改成同一个端口。打印 `30080 is free` 就不用改。

```bash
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
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab06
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
kubectl apply -f /root/lab06.yaml
kubectl -n lab06 rollout status deployment/web --timeout=180s
kubectl -n lab06 get svc web
kubectl -n lab06 get pods -o wide
curl -fsS http://192.168.100.10:30080/ | head -n 5
curl -fsS http://192.168.100.11:30080/ | head -n 5
curl -fsS http://192.168.100.12:30080/ | head -n 5
```

在 Windows 浏览器打开 `http://192.168.100.10:30080/`，再打开 `.11` 和 `.12` 的同一端口。

### 你应该看到

- Service 的 `TYPE` 是 `NodePort`，`PORT(S)` 里有 `80:30080/TCP`
- 三条 `curl` 的正文里都有 `Welcome to nginx`
- 浏览器三台节点都能打开 nginx 欢迎页
- Pod 所在的 `NODE` 只有一台，另外两台节点的 `30080` 同样能打开

### 清理

先关掉占着这些地址的浏览器标签，再删除：

```bash
kubectl delete namespace lab06 --wait=true --timeout=180s
rm -f /root/lab06.yaml
kubectl get namespace lab06
curl -m 3 -sS -o /dev/null -w '%{http_code}\n' http://192.168.100.10:30080/ || echo 'port closed'
```

最后一条连接失败并打印 `port closed`，说明节点上的 `30080` 已经收回。

## 练习 7：ConfigMap

命名空间 `lab07`。清单文件 `/root/lab07.yaml`。

### 这一节在练什么

ConfigMap 存放配置文本，Pod 用环境变量或文件读取。环境变量在容器启动时读入。改 ConfigMap 之后，已经在跑的进程仍持有原来的值，要等 Pod 按新配置重新创建，日志里才会变。

### 操作

```bash
cat >/root/lab07.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab07
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: web-config
  namespace: lab07
data:
  message: hello-lab07
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab07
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
EOF
kubectl apply -f /root/lab07.yaml
kubectl -n lab07 rollout status deployment/web --timeout=180s
POD=$(kubectl -n lab07 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab07 logs "$POD"
```

只改 ConfigMap，先看正在跑的这只 Pod：

```bash
kubectl -n lab07 patch configmap web-config --type merge -p '{"data":{"message":"hello-lab07-v2"}}'
kubectl -n lab07 exec "$POD" -- printenv MESSAGE
```

再让 Deployment 重建 Pod：

```bash
kubectl -n lab07 rollout restart deployment/web
kubectl -n lab07 rollout status deployment/web --timeout=180s
POD=$(kubectl -n lab07 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab07 logs "$POD"
```

### 你应该看到

- 第一次日志是 `hello-lab07`
- `patch` 之后，原来那只 Pod 的 `printenv MESSAGE` 仍是 `hello-lab07`
- `rollout restart` 之后，新 Pod 的日志是 `hello-lab07-v2`

配置也可以挂成文件。练习 9 和练习 14 会把 `index.html` 挂进 nginx 的网页目录。

### 清理

```bash
kubectl delete namespace lab07 --wait=true --timeout=180s
rm -f /root/lab07.yaml
kubectl get namespace lab07
```

## 练习 8：Secret

命名空间 `lab08`。清单文件 `/root/lab08.yaml`。

### 这一节在练什么

Secret 用来把口令交给 Pod，这样口令不用写进 Deployment 的环境变量字面量。清单里用 `stringData` 写明文，API 存成 `data` 字段里的 base64。有权限读到这个 Secret 的账号可以还原出原文。

本节只使用假口令 `lab-only`。

### 操作

```bash
cat >/root/lab08.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab08
---
apiVersion: v1
kind: Secret
metadata:
  name: web-secret
  namespace: lab08
type: Opaque
stringData:
  password: lab-only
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
          image: docker.io/library/busybox:1.36
          env:
            - name: PASSWORD
              valueFrom:
                secretKeyRef:
                  name: web-secret
                  key: password
          command: ['sh', '-c', 'echo "$PASSWORD"; sleep 3600']
EOF
kubectl apply -f /root/lab08.yaml
kubectl -n lab08 rollout status deployment/web --timeout=180s
kubectl -n lab08 get secret web-secret -o jsonpath='{.data.password}'
echo
kubectl -n lab08 get secret web-secret -o jsonpath='{.data.password}' | base64 -d
echo
POD=$(kubectl -n lab08 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab08 logs "$POD"
```

### 你应该看到

- 第一条 `jsonpath` 打印一串 base64，不是 `lab-only`
- `base64 -d` 之后是 `lab-only`
- Pod 日志是 `lab-only`

Headlamp 能打开 Secret 的内容。练习口令可以看，真实口令不要放进这个集群的练习清单。

### 清理

```bash
kubectl delete namespace lab08 --wait=true --timeout=180s
rm -f /root/lab08.yaml
kubectl get namespace lab08
```

## 练习 9：用已经装好的 Ingress 按域名转发

命名空间 `lab09`。清单文件 `/root/lab09.yaml`。

### 这一节在练什么

Ingress 描述「哪个 Host、哪条路径，交给哪个 Service」。真正听端口的是已经在 `ingress-nginx` 里运行的控制器，它的 Service 类型是 NodePort。本节不安装第二套入口，也不改 `ingress-nginx` 命名空间。

两个网站各有一个 Deployment、一个 ConfigMap 和一个 ClusterIP Service。Ingress 用域名把它们分开：

- `shop.lab.local` → `shop`
- `blog.lab.local` → `blog`

验收留下的 `demo` 如果还在，它占用了不带域名的路径 `/`。本节带上域名，请求会进到对应的练习服务。

Ingress 的 `ADDRESS` 列在这种 NodePort 装法里经常是空的。访问时用控制器的 NodePort，不看这一列。

### 操作

```bash
cat >/root/lab09.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab09
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: shop-html
  namespace: lab09
data:
  index.html: |
    shop-ok
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: blog-html
  namespace: lab09
data:
  index.html: |
    blog-ok
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: shop
  namespace: lab09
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
  namespace: lab09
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
  namespace: lab09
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
  namespace: lab09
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
  namespace: lab09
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
kubectl apply -f /root/lab09.yaml
kubectl -n lab09 rollout status deployment/shop --timeout=180s
kubectl -n lab09 rollout status deployment/blog --timeout=180s
kubectl -n lab09 get ingress sites
```

`apply` 若在 Ingress 上报 webhook 错误，等十几秒再执行一次 `kubectl apply -f /root/lab09.yaml`。

取出 ingress-nginx 已经在用的 HTTP NodePort，带 Host 头访问：

```bash
NP=$(kubectl -n ingress-nginx get svc ingress-nginx-controller -o jsonpath='{.spec.ports[?(@.name=="http")].nodePort}')
echo "$NP"
curl -fsS -H 'Host: shop.lab.local' "http://192.168.100.10:${NP}/"
curl -fsS -H 'Host: blog.lab.local' "http://192.168.100.10:${NP}/"
curl -fsS -H 'Host: shop.lab.local' "http://192.168.100.11:${NP}/"
curl -fsS -H 'Host: blog.lab.local' "http://192.168.100.12:${NP}/"
```

想在 Windows 浏览器里看时，用管理员权限编辑 `C:\Windows\System32\drivers\etc\hosts`，加上这两行，把端口换成上面打印的 `$NP`：

```text
192.168.100.10 shop.lab.local
192.168.100.10 blog.lab.local
```

然后打开 `http://shop.lab.local:端口/` 和 `http://blog.lab.local:端口/`。看完立刻删掉这两行，避免以后本机把这两个名字解析到实验集群。命令行那四条 `curl` 已经足够判定本节是否完成，hosts 这一步可以不做。

### 你应该看到

- 两个 Deployment 都是 `successfully rolled out`
- `shop.lab.local` 的响应正文是 `shop-ok`
- `blog.lab.local` 的响应正文是 `blog-ok`
- `.10`、`.11`、`.12` 都能通，因为流量进的是每台节点上的 ingress-nginx NodePort

Headlamp 里在 `lab09` 下能看到两只 Deployment、两个 Service 和一条 Ingress。`ingress-nginx` 命名空间里的控制器 Pod 保持原样。

### 清理

若改过 Windows 的 hosts，先删掉 `shop.lab.local` 和 `blog.lab.local` 那两行。

```bash
kubectl delete namespace lab09 --wait=true --timeout=180s
rm -f /root/lab09.yaml
kubectl get namespace lab09
kubectl -n ingress-nginx get pods
```

`lab09` 为 `NotFound`。`ingress-nginx` 里的控制器仍是 `Running`。再执行一次带 Host 的 `curl` 应不再返回 `shop-ok` 或 `blog-ok`。

## 练习 10：就绪探针和存活探针

命名空间 `lab10`。清单文件 `/root/lab10.yaml`，这一节会覆盖三次。

### 这一节在练什么

`Running` 表示容器进程还在。`READY` 为 `1/1` 才表示就绪探针通过，Service 会把地址写进 Endpoints，流量才会转过来。

存活探针失败时，kubelet 重启容器，Pod 的 `RESTARTS` 增加。

nginx 对 `/` 返回 200，对一个不存在的路径返回 404。探针把 404 当成失败。

### 操作

三份清单都带同一个 Service。就绪探针没通过时，这只 Pod 不会出现在它的 Endpoints 里。

清单 A：就绪探针指向一个不存在的路径，存活探针先检查 `/`，并留出时间让你观察，避免这一步就重启。

```bash
cat >/root/lab10.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab10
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
  namespace: lab10
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
EOF
kubectl apply -f /root/lab10.yaml
sleep 15
kubectl -n lab10 get pods
kubectl -n lab10 get endpoints web
```

清单 B：两个探针都检查 `/`。用下面的内容覆盖同一个文件。

```bash
cat >/root/lab10.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab10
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
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
          readinessProbe:
            httpGet:
              path: /
              port: 80
            initialDelaySeconds: 2
            periodSeconds: 5
            failureThreshold: 2
          livenessProbe:
            httpGet:
              path: /
              port: 80
            initialDelaySeconds: 5
            periodSeconds: 10
            failureThreshold: 3
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab10
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
EOF
kubectl apply -f /root/lab10.yaml
kubectl -n lab10 rollout status deployment/web --timeout=180s
kubectl -n lab10 get pods
kubectl -n lab10 get endpoints web
```

清单 C：就绪探针保持 `/`，存活探针指向不存在的路径，方便看到重启。

```bash
cat >/root/lab10.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab10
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
          image: docker.io/library/nginx:1.27
          ports:
            - containerPort: 80
          readinessProbe:
            httpGet:
              path: /
              port: 80
            initialDelaySeconds: 2
            periodSeconds: 5
            failureThreshold: 2
          livenessProbe:
            httpGet:
              path: /not-alive
              port: 80
            initialDelaySeconds: 3
            periodSeconds: 5
            failureThreshold: 1
---
apiVersion: v1
kind: Service
metadata:
  name: web
  namespace: lab10
spec:
  selector:
    app: web
  ports:
    - name: http
      port: 80
      targetPort: 80
EOF
kubectl apply -f /root/lab10.yaml
kubectl -n lab10 rollout status deployment/web --timeout=180s
sleep 20
kubectl -n lab10 get pods
```

看完重启次数后，把清单 B 再贴一次并 `kubectl apply -f /root/lab10.yaml`，让 Pod 回到两个探针都正常的状态。然后做清理。

### 你应该看到

- 清单 A 之后，`READY` 是 `0/1`，`STATUS` 仍是 `Running`。`endpoints web` 这一行在，`ENDPOINTS` 列是空的
- 清单 B 之后，`READY` 是 `1/1`，`endpoints web` 里有 Pod IP
- 清单 C 之后，`RESTARTS` 至少是 1

`describe pod` 的 Events 里能看到 readiness probe failed 或 liveness probe failed，路径和清单里写的一致。

### 清理

```bash
kubectl delete namespace lab10 --wait=true --timeout=180s
rm -f /root/lab10.yaml
kubectl get namespace lab10
```

## 练习 11：requests、limits 和 top

命名空间 `lab11`。清单文件 `/root/lab11.yaml`。

### 这一节在练什么

`requests` 是调度时向节点申报的用量，调度器按它判断节点还够不够。`limits` 是这只容器最多能用到的 CPU 和内存。metrics-server 已经装好，`kubectl top` 看的是实际用量，和 requests 的数字不是同一个值。

本节的数字很小，只为了在 `describe` 里看清这两栏。nginx 空载用不到这些上限。

### 操作

```bash
cat >/root/lab11.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab11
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
EOF
kubectl apply -f /root/lab11.yaml
kubectl -n lab11 rollout status deployment/web --timeout=180s
kubectl -n lab11 describe pod -l app=web
kubectl -n lab11 top pod
```

### 你应该看到

- `describe` 输出里有 `Limits` 的 `cpu: 200m`、`memory: 128Mi`，以及 `Requests` 的 `cpu: 50m`、`memory: 32Mi`
- `top pod` 有一行 CPU 和内存。刚创建时若提示 metrics 还没有，等一分钟再执行一次

`50m` 表示 0.05 个 CPU，`32Mi` 表示 32 兆字节内存。

### 清理

```bash
kubectl delete namespace lab11 --wait=true --timeout=180s
rm -f /root/lab11.yaml
kubectl get namespace lab11
```

## 练习 12：PVC 和 local-path

命名空间 `lab12`。清单文件 `/root/lab12.yaml`。

### 这一节在练什么

容器自己的文件系统随 Pod 一起消失，写在 `/tmp` 里的文件也是这样。PVC 向 StorageClass 要一块盘。本集群的默认类是 `local-path`，它在 Pod 被调度到的那台 worker 上建一个目录，再挂进容器。

这个类的 `volumeBindingMode` 是 `WaitForFirstConsumer`：还没有 Pod 使用时，PVC 保持 `Pending`，这是预期现象。Pod 调度成功后变成 `Bound`。

`ReadWriteOnce` 表示这块盘同时只挂给一个节点。副本数保持 1。新 Pod 会被调度回这块盘所在的那台 worker，所以文件还在，`NODE` 也和删掉之前相同。

### 操作

```bash
cat >/root/lab12.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab12
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: nginx-html
  namespace: lab12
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
  namespace: lab12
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
          command: ['sh', '-c', 'if [ ! -f /html/index.html ]; then echo lab12-ok > /html/index.html; fi']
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
kubectl apply -f /root/lab12.yaml
kubectl -n lab12 rollout status deployment/web --timeout=180s
kubectl -n lab12 get pvc,pod -o wide
kubectl get pv
```

刚 apply 的几秒里 PVC 可以是 `Pending`。等 Pod 变成 `Running` 后再看，应为 `Bound`。

往页面文件里追加一行，并在容器自己的 `/tmp` 里写一个对照文件：

```bash
POD=$(kubectl -n lab12 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
NODE=$(kubectl -n lab12 get pod "$POD" -o jsonpath='{.spec.nodeName}')
echo "$POD on $NODE"
kubectl -n lab12 exec "$POD" -- sh -c 'echo second >> /usr/share/nginx/html/index.html'
kubectl -n lab12 exec "$POD" -- sh -c 'echo temp-data > /tmp/gone.txt'
kubectl -n lab12 exec "$POD" -- cat /usr/share/nginx/html/index.html
```

删掉 Pod，等 Deployment 补上一只，再读这两个路径：

```bash
kubectl -n lab12 delete pod -l app=web
kubectl -n lab12 rollout status deployment/web --timeout=180s
POD=$(kubectl -n lab12 get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl -n lab12 get pod "$POD" -o wide
kubectl -n lab12 exec "$POD" -- cat /usr/share/nginx/html/index.html
kubectl -n lab12 exec "$POD" -- cat /tmp/gone.txt
```

### 你应该看到

- PVC `nginx-html` 是 `Bound`，`CAPACITY` 约 `50Mi`，`STORAGECLASS` 是 `local-path`
- `kubectl get pv` 里有一条，`CLAIM` 是 `lab12/nginx-html`。这条 PV 是集群级对象，名字由 provisioner 生成
- 追加之后，`index.html` 里有 `lab12-ok` 和 `second` 两行
- 新 Pod 的 `NODE` 仍是删掉之前打印的那台 worker
- 新 Pod 里 `index.html` 仍有这两行
- `cat /tmp/gone.txt` 提示文件不存在。`/tmp` 在容器里，跟着上一只 Pod 一起没了

initContainer 只在 `index.html` 不存在时写入 `lab12-ok`，所以重建 Pod 时不会把 `second` 盖掉。

### 清理

删掉命名空间时，PVC 会跟着删除。local-path 的回收策略是 Delete，对应的 PV 和那台 worker 上的目录也应一起去掉。

```bash
kubectl delete namespace lab12 --wait=true --timeout=180s
rm -f /root/lab12.yaml
kubectl get namespace lab12
kubectl get pv -o custom-columns=NAME:.metadata.name,CLAIM:.spec.claimRef.namespace,STATUS:.status.phase
```

`lab12` 为 `NotFound`。`CLAIM` 列里没有 `lab12`。

若两分钟后仍有一条 `CLAIM` 为 `lab12` 的 PV，只删这一条，名字换成上一条命令打出来的 `NAME`：

```bash
kubectl delete pv 这一条的NAME
```

不要删除 `CLAIM` 属于 `demo` 或其他命名空间的 PV。

## 练习 13：Job

命名空间 `lab13`。清单文件 `/root/lab13.yaml`。

### 这一节在练什么

Job 用来跑会结束的任务。容器正常退出后，Pod 变成 `Succeeded` 并留下来，方便看日志。`restartPolicy: Never` 表示失败时不在同一只容器里原地死循环，而是按 Job 的规则再起 Pod。`backoffLimit: 2` 是失败后最多再试的次数。

Deployment 的 Pod 则要一直运行，所以前面的练习用 `sleep` 把进程留住。

### 操作

```bash
cat >/root/lab13.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab13
---
apiVersion: batch/v1
kind: Job
metadata:
  name: hello
  namespace: lab13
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
kubectl apply -f /root/lab13.yaml
kubectl -n lab13 wait --for=condition=complete job/hello --timeout=120s
kubectl -n lab13 get job,pods
kubectl -n lab13 logs job/hello
```

### 你应该看到

- Job 的 `COMPLETIONS` 是 `1/1`
- Pod 的 `STATUS` 是 `Completed`
- 日志是 `job-ok`

这只 `Completed` 的 Pod 留在命名空间里是正常结果。清理时一起删掉，避免以后 `kubectl get pods -A` 里堆着练习任务。

### 清理

```bash
kubectl delete namespace lab13 --wait=true --timeout=180s
rm -f /root/lab13.yaml
kubectl get namespace lab13
```

## 练习 14：拼成一个能访问的网站

命名空间 `lab14`。清单文件 `/root/lab14.yaml`。

### 这一节在练什么

把前面的对象放进同一次发布：ConfigMap 提供页面，Deployment 维持 2 个带探针和资源申报的副本，ClusterIP Service 作为稳定入口，Ingress 借用已经装好的 ingress-nginx，用域名从节点 IP 访问。

这一节不用 PVC。local-path 的盘一次只挂在一台节点上，两个副本要能分别调度，页面就放在 ConfigMap 里，每只 Pod 挂同一份配置。

### 操作

```bash
cat >/root/lab14.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: lab14
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: web-html
  namespace: lab14
data:
  index.html: |
    lab14-ok
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: lab14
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
  namespace: lab14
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
  namespace: lab14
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
kubectl apply -f /root/lab14.yaml
kubectl -n lab14 rollout status deployment/web --timeout=180s
kubectl -n lab14 get pods -o wide
kubectl -n lab14 get endpoints web
kubectl -n lab14 top pod
```

`top` 若暂时没有数据，等一分钟再看，不挡住下面的访问检查。

```bash
NP=$(kubectl -n ingress-nginx get svc ingress-nginx-controller -o jsonpath='{.spec.ports[?(@.name=="http")].nodePort}')
echo "$NP"
curl -fsS -H 'Host: app.lab.local' "http://192.168.100.10:${NP}/"
curl -fsS -H 'Host: app.lab.local' "http://192.168.100.11:${NP}/"
curl -fsS -H 'Host: app.lab.local' "http://192.168.100.12:${NP}/"
```

多执行几次下面这条，两次结果里的 Pod 名字可以不同，因为 Service 会分到两只就绪的 Pod 上。页面正文相同：

```bash
curl -fsS -H 'Host: app.lab.local' "http://192.168.100.10:${NP}/"
```

要在浏览器里看，可临时把一行写进 Windows 的 hosts，端口换成上面的 `$NP`：

```text
192.168.100.10 app.lab.local
```

打开 `http://app.lab.local:端口/`。看完删掉这一行。四条里的 `curl` 已经能判定本节是否完成。

在 Headlamp 里选中 `lab14`，顺着 Deployment → Pod → Service → Ingress 看一遍。两只 Pod 的节点应是 worker。

### 你应该看到

- 两只 Pod 都是 `Running`，`READY` 为 `1/1`，`NODE` 里没有 `k8s-master`
- `endpoints web` 里有两个 `10.244.` 地址
- 三次 `curl` 的正文都是 `lab14-ok`

### 清理

若改过 hosts，先删掉 `app.lab.local` 那一行。

```bash
kubectl delete namespace lab14 --wait=true --timeout=180s
rm -f /root/lab14.yaml
kubectl get namespace lab14
```

然后做下面的收尾，确认 14 节练习都没有留在集群里。

## 全部练习做完之后

对照练习 0 记下的命名空间。`diff` 没有任何输出，就说明现在的命名空间和练习前一致。

```bash
kubectl get ns -o name | sort > /root/ns-after-labs.txt
diff /root/ns-before-labs.txt /root/ns-after-labs.txt
kubectl get pods -A | grep -E 'lab[0-9]' || echo 'no lab pods'
kubectl -n default get pods
kubectl get pv -o custom-columns=NAME:.metadata.name,CLAIM:.spec.claimRef.namespace,STATUS:.status.phase
rm -f /root/ns-before-labs.txt /root/ns-after-labs.txt /root/lab*.yaml
kubectl get nodes
kubectl -n headlamp get pods
kubectl -n ingress-nginx get pods
```

对照结果：

- `diff` 无输出。若出现 `> namespace/lab` 开头的行，那个练习的清理还没做完，回到对应一节执行删除
- `no lab pods`
- `default` 里是 `No resources found`。若这里多了 Pod，删掉这一个 Pod，保留 `default` 命名空间
- PV 的 `CLAIM` 列里没有 `lab12`
- 三个节点仍是 `Ready`
- `headlamp` 和 `ingress-nginx` 的 Pod 仍是 `Running`

`diff` 里若出现 `< namespace/...`，表示练习前就有的命名空间被删了。按 [MANUAL.md](MANUAL.md) 把对应的组件装回去。练习的清理命令只删除 `lab01` 到 `lab14`。

Headlamp 里刷新后，命名空间列表应回到练习前的样子，三台节点仍在。

master 上若还留着某一节的清单，最后一条 `rm` 会清掉 `/root/lab*.yaml`。`/root/headlamp.yaml`、`/root/demo-nginx.yaml` 以及 kubeconfig、`/root/join.sh` 都不在这个范围内，会留下来。

## 以后自己试的时候

先建一个新的命名空间，例如 `lab15`，对象都放进去。做完执行：

```bash
kubectl delete namespace lab15 --wait=true --timeout=180s
```

可以接着试这些方向：对练习 14 那样的 Deployment 做一次 `set env` 和 `rollout undo`；把一个服务只留 ClusterIP，外面只走 Ingress；用 `kubectl explain deployment.spec` 看字段说明。CronJob、HorizontalPodAutoscaler、NetworkPolicy 也仍然单独放一个命名空间，做完就删。

## 命令速查

这些命令里的 `labNN` 和名字换成当前练习的实际值。

```bash
kubectl get nodes -o wide
kubectl get ns
kubectl -n labNN get pods -o wide
kubectl -n labNN describe pod
kubectl -n labNN logs 部署名或Pod名
kubectl -n labNN get svc,endpoints,ingress
kubectl -n labNN get events --sort-by=.lastTimestamp
kubectl -n labNN rollout status deployment/web
kubectl -n labNN rollout history deployment/web
kubectl -n labNN rollout undo deployment/web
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
