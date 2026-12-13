# Descoberta da CNI Nativa (Flannel) no Talos Linux — Tarefa 3

- **Data da coleta:** 2026-12-12T18:03:25-03:00
- **Cenário:** `ha` (`talos-cluster-ha`)
- **Nó inspecionado via Talos API:** `talos-xmr-vr2` · VM `talos-worker-2` (`192.168.56.212`)

---

## O que destacar na apostila

- **Cada nó recebe uma sub-rede exclusiva** dentro de `10.244.0.0/16` (ex.: `10.244.1.0/24`, `10.244.4.0/24`, `10.244.5.0/24`; no cluster atual: `10.244.4.0/24`, `10.244.0.0/24`, `10.244.3.0/24`, `10.244.2.0/24`, `10.244.1.0/24`, `10.244.5.0/24`).
- **A bridge local `cni0` conecta os Pods locais (`veth*`)**, enquanto a interface **`flannel.1` encapsula pacotes em VXLAN (UDP 4789)** e envia pela rede Host-only (`192.168.56.0/24`) até os outros nós.
- **Mesmo sem shell/SSH no Talos** (arquitetura imutável e minimalista), os comandos **`talosctl get links`** e **`talosctl get routes`** expõem toda a pilha de rede diretamente via API.

---

## 1. DaemonSets e Pods do Flannel e `kube-proxy`

Comando executado:
```bash
kubectl get ds,pods -n kube-system -l 'k8s-app in (flannel,kube-proxy)' -o wide
```

Saída:
```text
NAME                          DESIRED   CURRENT   READY   UP-TO-DATE   AVAILABLE   NODE SELECTOR   AGE   CONTAINERS     IMAGES                               SELECTOR
daemonset.apps/kube-flannel   6         6         6       6            6           <none>          23h   kube-flannel   ghcr.io/siderolabs/flannel:0.28.9    k8s-app=flannel,tier=node
daemonset.apps/kube-proxy     6         6         6       6            6           <none>          23h   kube-proxy     registry.k8s.io/kube-proxy:v1.37.1   k8s-app=kube-proxy,tier=node

NAME                     READY   STATUS    RESTARTS       AGE     IP               NODE            NOMINATED NODE   READINESS GATES
pod/kube-flannel-c5x58   1/1     Running   7 (3h3m ago)   23h     192.168.56.212   talos-xmr-vr2   <none>           <none>
pod/kube-flannel-mszzq   1/1     Running   1 (3h3m ago)   3h39m   192.168.56.213   talos-z8f-e8j   <none>           <none>
pod/kube-flannel-nfmdb   1/1     Running   6 (3h4m ago)   23h     192.168.56.203   talos-xa3-5if   <none>           <none>
pod/kube-flannel-prkkn   1/1     Running   0              169m    192.168.56.201   talos-deq-4wg   <none>           <none>
pod/kube-flannel-psznj   1/1     Running   0              155m    192.168.56.202   talos-o1w-ftw   <none>           <none>
pod/kube-flannel-q964z   1/1     Running   5 (3h3m ago)   22h     192.168.56.211   talos-84o-cj6   <none>           <none>
pod/kube-proxy-7nwq7     1/1     Running   5 (3h3m ago)   22h     192.168.56.211   talos-84o-cj6   <none>           <none>
pod/kube-proxy-8pln4     1/1     Running   6 (3h4m ago)   23h     192.168.56.203   talos-xa3-5if   <none>           <none>
pod/kube-proxy-gjchl     1/1     Running   7 (3h3m ago)   23h     192.168.56.212   talos-xmr-vr2   <none>           <none>
pod/kube-proxy-pm87f     1/1     Running   1 (3h3m ago)   3h39m   192.168.56.213   talos-z8f-e8j   <none>           <none>
pod/kube-proxy-v62br     1/1     Running   0              155m    192.168.56.202   talos-o1w-ftw   <none>           <none>
pod/kube-proxy-xq2f8     1/1     Running   0              169m    192.168.56.201   talos-deq-4wg   <none>           <none>
```

---

## 2. Configuração do Flannel (`kube-flannel-cfg`) — CIDR e VXLAN

Comando executado:
```bash
kubectl get cm kube-flannel-cfg -n kube-system -o yaml
```

Saída:
```yaml
apiVersion: v1
data:
  cni-conf.json: |-
    {
      "name": "cbr0",
      "cniVersion": "1.0.0",
      "plugins": [
        {
          "type": "flannel",
          "delegate": {
            "hairpinMode": true,
            "isDefaultGateway": true
          }
        },
        {
          "type": "portmap",
          "capabilities": {
            "portMappings": true
          }
        }
      ]
    }
  net-conf.json: |-
    {
      "Network": "10.244.0.0/16",
      "EnableNFTables": true,
      "Backend": {
        "Port": 4789,
        "Type": "vxlan"
      }
    }
kind: ConfigMap
metadata:
  annotations:
    config.k8s.io/owning-inventory: talos-bootstrap-manifests-inventory
  creationTimestamp: "2026-12-11T21:17:39Z"
  labels:
    k8s-app: flannel
    tier: node
  name: kube-flannel-cfg
  namespace: kube-system
  resourceVersion: "246"
  uid: 9f7f4a58-5cf3-46af-a8ae-171a5afa23c1
```

---

## 3. Sub-redes `podCIDR` por Nó

Comando executado:
```bash
kubectl get nodes -o custom-columns=NODE:.metadata.name,INTERNAL-IP:.status.addresses[0].address,POD-CIDR:.spec.podCIDR
```

Saída:
```text
NODE            INTERNAL-IP      POD-CIDR
talos-84o-cj6   192.168.56.211   10.244.4.0/24
talos-deq-4wg   192.168.56.201   10.244.0.0/24
talos-o1w-ftw   192.168.56.202   10.244.3.0/24
talos-xa3-5if   192.168.56.203   10.244.2.0/24
talos-xmr-vr2   192.168.56.212   10.244.1.0/24
talos-z8f-e8j   192.168.56.213   10.244.5.0/24
```

---

## 4. Interfaces Virtuais no Talos (`flannel.1`, `cni0`, `veth*`)

Comando executado:
```bash
talosctl get links --nodes 192.168.56.212
```

Saída:
```text
NODE             NAMESPACE   TYPE         ID             VERSION   ALIAS   TYPE       KIND     HW ADDR                                           OPER STATE   LINK STATE
192.168.56.212   network     LinkStatus   bond0          1                 ether      bond     12:77:7c:ef:60:0a                                 down         false
192.168.56.212   network     LinkStatus   cni0           5                 ether      bridge   f2:ab:38:bd:a7:9c                                 up           true
192.168.56.212   network     LinkStatus   dummy0         1                 ether      dummy    fe:20:a1:59:98:df                                 down         false
192.168.56.212   network     LinkStatus   enp0s3         3                 ether               08:00:27:61:d7:2d                                 up           true
192.168.56.212   network     LinkStatus   enp0s8         3                 ether               08:00:27:b5:9d:4b                                 up           true
192.168.56.212   network     LinkStatus   flannel.1      2                 ether      vxlan    6a:22:48:96:31:1c                                 unknown      true
192.168.56.212   network     LinkStatus   ip6tnl0        1                 tunnel6    ip6tnl   00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00   down         false
192.168.56.212   network     LinkStatus   lo             2                 loopback            00:00:00:00:00:00                                 unknown      true
192.168.56.212   network     LinkStatus   sit0           1                 sit        sit      00:00:00:00                                       down         false
192.168.56.212   network     LinkStatus   teql0          1                 void                                                                  down         false
192.168.56.212   network     LinkStatus   tunl0          1                 ipip       ipip     00:00:00:00                                       down         false
192.168.56.212   network     LinkStatus   veth4c43b315   2                 ether      veth     92:87:2f:61:8a:6f                                 up           true
192.168.56.212   network     LinkStatus   veth6d4ba4e3   3                 ether      veth     96:04:a2:30:ea:f8                                 up           true
192.168.56.212   network     LinkStatus   veth83cad26a   1                 ether      veth     5a:a1:71:c5:cd:7b                                 up           true
192.168.56.212   network     LinkStatus   vethb0dd8263   3                 ether      veth     16:4e:bd:55:c4:9c                                 up           true
```

---

## 5. Tabela de Rotas no Talos (Roteamento entre Sub-redes de Pods)

Comando executado:
```bash
talosctl get routes --nodes 192.168.56.212
```

Saída:
```text
NODE             NAMESPACE   TYPE          ID                                                              VERSION   DESTINATION                               GATEWAY      LINK           METRIC
192.168.56.212   network     RouteStatus   cni0/inet6//fe80::/64/256                                       2         fe80::/64                                              cni0           256
192.168.56.212   network     RouteStatus   enp0s3/inet6//fd17:625c:f037:2::/64/256                         1         fd17:625c:f037:2::/64                                  enp0s3         256
192.168.56.212   network     RouteStatus   enp0s3/inet6//fe80::/64/256                                     1         fe80::/64                                              enp0s3         256
192.168.56.212   network     RouteStatus   enp0s3/inet6/fe80::2//1024                                      1                                                   fe80::2      enp0s3         1024
192.168.56.212   network     RouteStatus   enp0s8/inet6//fe80::/64/256                                     1         fe80::/64                                              enp0s8         256
192.168.56.212   network     RouteStatus   flannel.1/inet6//fe80::/64/256                                  1         fe80::/64                                              flannel.1      256
192.168.56.212   network     RouteStatus   inet4//10.0.2.0/24/1024                                         1         10.0.2.0/24                                            enp0s3         1024
192.168.56.212   network     RouteStatus   inet4//10.244.1.0/24/0                                          1         10.244.1.0/24                                          cni0           0
192.168.56.212   network     RouteStatus   inet4//192.168.56.0/24/1024                                     1         192.168.56.0/24                                        enp0s8         1024
192.168.56.212   network     RouteStatus   inet4/10.0.2.2//1024                                            1                                                   10.0.2.2     enp0s3         1024
192.168.56.212   network     RouteStatus   inet4/10.244.0.0/10.244.0.0/24/0                                1         10.244.0.0/24                             10.244.0.0   flannel.1      0
192.168.56.212   network     RouteStatus   inet4/10.244.2.0/10.244.2.0/24/0                                1         10.244.2.0/24                             10.244.2.0   flannel.1      0
192.168.56.212   network     RouteStatus   inet4/10.244.3.0/10.244.3.0/24/0                                1         10.244.3.0/24                             10.244.3.0   flannel.1      0
192.168.56.212   network     RouteStatus   inet4/10.244.4.0/10.244.4.0/24/0                                1         10.244.4.0/24                             10.244.4.0   flannel.1      0
192.168.56.212   network     RouteStatus   inet4/10.244.5.0/10.244.5.0/24/0                                1         10.244.5.0/24                             10.244.5.0   flannel.1      0
192.168.56.212   network     RouteStatus   local/cni0/inet6//fe80::/128/0                                  1         fe80::/128                                             cni0           0
192.168.56.212   network     RouteStatus   local/cni0/inet6//fe80::f0ab:38ff:febd:a79c/128/0               1         fe80::f0ab:38ff:febd:a79c/128                          cni0           0
192.168.56.212   network     RouteStatus   local/cni0/inet6//ff00::/8/256                                  2         ff00::/8                                               cni0           256
192.168.56.212   network     RouteStatus   local/enp0s3/inet6//fd17:625c:f037:2::/128/0                    1         fd17:625c:f037:2::/128                                 enp0s3         0
192.168.56.212   network     RouteStatus   local/enp0s3/inet6//fd17:625c:f037:2:a00:27ff:fe61:d72d/128/0   1         fd17:625c:f037:2:a00:27ff:fe61:d72d/128                enp0s3         0
192.168.56.212   network     RouteStatus   local/enp0s3/inet6//fe80::/128/0                                1         fe80::/128                                             enp0s3         0
192.168.56.212   network     RouteStatus   local/enp0s3/inet6//fe80::a00:27ff:fe61:d72d/128/0              1         fe80::a00:27ff:fe61:d72d/128                           enp0s3         0
192.168.56.212   network     RouteStatus   local/enp0s3/inet6//ff00::/8/256                                1         ff00::/8                                               enp0s3         256
192.168.56.212   network     RouteStatus   local/enp0s8/inet6//fe80::/128/0                                1         fe80::/128                                             enp0s8         0
192.168.56.212   network     RouteStatus   local/enp0s8/inet6//fe80::a00:27ff:feb5:9d4b/128/0              1         fe80::a00:27ff:feb5:9d4b/128                           enp0s8         0
192.168.56.212   network     RouteStatus   local/enp0s8/inet6//ff00::/8/256                                1         ff00::/8                                               enp0s8         256
192.168.56.212   network     RouteStatus   local/flannel.1/inet6//fe80::/128/0                             1         fe80::/128                                             flannel.1      0
192.168.56.212   network     RouteStatus   local/flannel.1/inet6//fe80::6822:48ff:fe96:311c/128/0          1         fe80::6822:48ff:fe96:311c/128                          flannel.1      0
192.168.56.212   network     RouteStatus   local/flannel.1/inet6//ff00::/8/256                             1         ff00::/8                                               flannel.1      256
192.168.56.212   network     RouteStatus   local/inet4//10.0.2.15/32/0                                     1         10.0.2.15/32                                           enp0s3         0
192.168.56.212   network     RouteStatus   local/inet4//10.0.2.255/32/0                                    1         10.0.2.255/32                                          enp0s3         0
192.168.56.212   network     RouteStatus   local/inet4//10.244.1.0/32/0                                    1         10.244.1.0/32                                          flannel.1      0
192.168.56.212   network     RouteStatus   local/inet4//10.244.1.1/32/0                                    1         10.244.1.1/32                                          cni0           0
192.168.56.212   network     RouteStatus   local/inet4//10.244.1.255/32/0                                  1         10.244.1.255/32                                        cni0           0
192.168.56.212   network     RouteStatus   local/inet4//127.0.0.0/8/0                                      1         127.0.0.0/8                                            lo             0
192.168.56.212   network     RouteStatus   local/inet4//127.0.0.1/32/0                                     1         127.0.0.1/32                                           lo             0
192.168.56.212   network     RouteStatus   local/inet4//127.255.255.255/32/0                               1         127.255.255.255/32                                     lo             0
192.168.56.212   network     RouteStatus   local/inet4//169.254.116.108/32/0                               1         169.254.116.108/32                                     lo             0
192.168.56.212   network     RouteStatus   local/inet4//192.168.56.212/32/0                                1         192.168.56.212/32                                      enp0s8         0
192.168.56.212   network     RouteStatus   local/inet4//192.168.56.255/32/0                                1         192.168.56.255/32                                      enp0s8         0
192.168.56.212   network     RouteStatus   local/lo/inet6//::1/128/0                                       1         ::1/128                                                lo             0
192.168.56.212   network     RouteStatus   local/veth4c43b315/inet6//fe80::/128/0                          1         fe80::/128                                             veth4c43b315   0
192.168.56.212   network     RouteStatus   local/veth4c43b315/inet6//fe80::9087:2fff:fe61:8a6f/128/0       1         fe80::9087:2fff:fe61:8a6f/128                          veth4c43b315   0
192.168.56.212   network     RouteStatus   local/veth4c43b315/inet6//ff00::/8/256                          1         ff00::/8                                               veth4c43b315   256
192.168.56.212   network     RouteStatus   local/veth6d4ba4e3/inet6//fe80::/128/0                          1         fe80::/128                                             veth6d4ba4e3   0
192.168.56.212   network     RouteStatus   local/veth6d4ba4e3/inet6//fe80::9404:a2ff:fe30:eaf8/128/0       1         fe80::9404:a2ff:fe30:eaf8/128                          veth6d4ba4e3   0
192.168.56.212   network     RouteStatus   local/veth6d4ba4e3/inet6//ff00::/8/256                          1         ff00::/8                                               veth6d4ba4e3   256
192.168.56.212   network     RouteStatus   local/veth83cad26a/inet6//fe80::/128/0                          1         fe80::/128                                             veth83cad26a   0
192.168.56.212   network     RouteStatus   local/veth83cad26a/inet6//fe80::58a1:71ff:fec5:cd7b/128/0       1         fe80::58a1:71ff:fec5:cd7b/128                          veth83cad26a   0
192.168.56.212   network     RouteStatus   local/veth83cad26a/inet6//ff00::/8/256                          1         ff00::/8                                               veth83cad26a   256
192.168.56.212   network     RouteStatus   local/vethb0dd8263/inet6//fe80::/128/0                          1         fe80::/128                                             vethb0dd8263   0
192.168.56.212   network     RouteStatus   local/vethb0dd8263/inet6//fe80::144e:bdff:fe55:c49c/128/0       1         fe80::144e:bdff:fe55:c49c/128                          vethb0dd8263   0
192.168.56.212   network     RouteStatus   local/vethb0dd8263/inet6//ff00::/8/256                          1         ff00::/8                                               vethb0dd8263   256
192.168.56.212   network     RouteStatus   veth4c43b315/inet6//fe80::/64/256                               1         fe80::/64                                              veth4c43b315   256
192.168.56.212   network     RouteStatus   veth6d4ba4e3/inet6//fe80::/64/256                               1         fe80::/64                                              veth6d4ba4e3   256
192.168.56.212   network     RouteStatus   veth83cad26a/inet6//fe80::/64/256                               1         fe80::/64                                              veth83cad26a   256
192.168.56.212   network     RouteStatus   vethb0dd8263/inet6//fe80::/64/256                               1         fe80::/64                                              vethb0dd8263   256
```
