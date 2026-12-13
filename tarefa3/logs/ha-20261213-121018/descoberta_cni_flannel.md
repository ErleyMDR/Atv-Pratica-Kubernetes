# Descoberta da CNI Nativa (Flannel) no Talos Linux — Tarefa 3

- **Data da coleta:** 2026-12-13T12:10:18-03:00
- **Cenário:** `ha` (`talos-cluster-ha`)
- **Nó inspecionado via Talos API:** `talos-6hm-7r0` · VM `talos-worker-2` (`192.168.56.212`)

---

## O que destacar na apostila

- **Cada nó recebe uma sub-rede exclusiva** dentro de `10.244.0.0/16` (ex.: `10.244.1.0/24`, `10.244.4.0/24`, `10.244.5.0/24`; no cluster atual: `10.244.0.0/24`, `10.244.2.0/24`, `10.244.5.0/24`, `10.244.1.0/24`, `10.244.3.0/24`, `10.244.4.0/24`).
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
daemonset.apps/kube-flannel   6         6         6       6            6           <none>          29m   kube-flannel   ghcr.io/siderolabs/flannel:0.28.9    k8s-app=flannel,tier=node
daemonset.apps/kube-proxy     6         6         6       6            6           <none>          29m   kube-proxy     registry.k8s.io/kube-proxy:v1.37.1   k8s-app=kube-proxy,tier=node

NAME                     READY   STATUS    RESTARTS      AGE   IP               NODE            NOMINATED NODE   READINESS GATES
pod/kube-flannel-7x8wc   1/1     Running   0             29m   192.168.56.213   talos-owq-5zt   <none>           <none>
pod/kube-flannel-fb5mj   1/1     Running   1 (15m ago)   29m   192.168.56.201   talos-8l3-936   <none>           <none>
pod/kube-flannel-jlbfb   1/1     Running   0             29m   192.168.56.203   talos-161-b9z   <none>           <none>
pod/kube-flannel-khkn4   1/1     Running   0             29m   192.168.56.212   talos-6hm-7r0   <none>           <none>
pod/kube-flannel-lsw2b   1/1     Running   0             29m   192.168.56.202   talos-0if-py8   <none>           <none>
pod/kube-flannel-w558l   1/1     Running   1 (14m ago)   29m   192.168.56.211   talos-iwi-e6v   <none>           <none>
pod/kube-proxy-8zfcl     1/1     Running   0             29m   192.168.56.213   talos-owq-5zt   <none>           <none>
pod/kube-proxy-ktwt7     1/1     Running   0             29m   192.168.56.212   talos-6hm-7r0   <none>           <none>
pod/kube-proxy-nmmgr     1/1     Running   0             29m   192.168.56.202   talos-0if-py8   <none>           <none>
pod/kube-proxy-qskgb     1/1     Running   1 (14m ago)   29m   192.168.56.211   talos-iwi-e6v   <none>           <none>
pod/kube-proxy-sc4x9     1/1     Running   1 (15m ago)   29m   192.168.56.201   talos-8l3-936   <none>           <none>
pod/kube-proxy-tc69r     1/1     Running   0             29m   192.168.56.203   talos-161-b9z   <none>           <none>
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
  creationTimestamp: "2026-12-13T14:40:24Z"
  labels:
    k8s-app: flannel
    tier: node
  name: kube-flannel-cfg
  namespace: kube-system
  resourceVersion: "263"
  uid: 1110d0cd-1fc3-4c42-9448-8de7eaaa566d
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
talos-0if-py8   192.168.56.202   10.244.0.0/24
talos-161-b9z   192.168.56.203   10.244.2.0/24
talos-6hm-7r0   192.168.56.212   10.244.5.0/24
talos-8l3-936   192.168.56.201   10.244.1.0/24
talos-iwi-e6v   192.168.56.211   10.244.3.0/24
talos-owq-5zt   192.168.56.213   10.244.4.0/24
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
192.168.56.212   network     LinkStatus   bond0          1                 ether      bond     9e:c5:30:3e:d3:65                                 down         false
192.168.56.212   network     LinkStatus   cni0           6                 ether      bridge   1e:b1:9a:81:93:1b                                 up           true
192.168.56.212   network     LinkStatus   dummy0         1                 ether      dummy    5a:e9:48:f6:4c:f8                                 down         false
192.168.56.212   network     LinkStatus   enp0s3         2                 ether               08:00:27:60:03:f3                                 up           true
192.168.56.212   network     LinkStatus   enp0s8         3                 ether               08:00:27:5a:d2:1d                                 up           true
192.168.56.212   network     LinkStatus   flannel.1      2                 ether      vxlan    76:07:51:b0:be:4b                                 unknown      true
192.168.56.212   network     LinkStatus   ip6tnl0        1                 tunnel6    ip6tnl   00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00   down         false
192.168.56.212   network     LinkStatus   lo             2                 loopback            00:00:00:00:00:00                                 unknown      true
192.168.56.212   network     LinkStatus   sit0           1                 sit        sit      00:00:00:00                                       down         false
192.168.56.212   network     LinkStatus   teql0          1                 void                                                                  down         false
192.168.56.212   network     LinkStatus   tunl0          1                 ipip       ipip     00:00:00:00                                       down         false
192.168.56.212   network     LinkStatus   veth0f0c7a11   3                 ether      veth     fe:cf:4f:e5:ea:b0                                 up           true
192.168.56.212   network     LinkStatus   veth4d385c78   3                 ether      veth     2e:a8:af:82:7b:27                                 up           true
192.168.56.212   network     LinkStatus   vethc2dc4250   3                 ether      veth     9e:4b:84:ae:80:d2                                 up           true
192.168.56.212   network     LinkStatus   vethf8727e86   2                 ether      veth     72:fd:6d:b8:9c:81                                 up           true
```

---

## 5. Tabela de Rotas no Talos (Roteamento entre Sub-redes de Pods)

Comando executado:
```bash
talosctl get routes --nodes 192.168.56.212
```

Saída:
```text
NODE             NAMESPACE   TYPE          ID                                                             VERSION   DESTINATION                              GATEWAY      LINK           METRIC
192.168.56.212   network     RouteStatus   cni0/inet6//fe80::/64/256                                      4         fe80::/64                                             cni0           256
192.168.56.212   network     RouteStatus   enp0s3/inet6//fd17:625c:f037:2::/64/256                        1         fd17:625c:f037:2::/64                                 enp0s3         256
192.168.56.212   network     RouteStatus   enp0s3/inet6//fe80::/64/256                                    1         fe80::/64                                             enp0s3         256
192.168.56.212   network     RouteStatus   enp0s3/inet6/fe80::2//1024                                     1                                                  fe80::2      enp0s3         1024
192.168.56.212   network     RouteStatus   enp0s8/inet6//fe80::/64/256                                    1         fe80::/64                                             enp0s8         256
192.168.56.212   network     RouteStatus   flannel.1/inet6//fe80::/64/256                                 1         fe80::/64                                             flannel.1      256
192.168.56.212   network     RouteStatus   inet4//10.0.2.0/24/1024                                        1         10.0.2.0/24                                           enp0s3         1024
192.168.56.212   network     RouteStatus   inet4//10.244.5.0/24/0                                         3         10.244.5.0/24                                         cni0           0
192.168.56.212   network     RouteStatus   inet4//192.168.56.0/24/1024                                    1         192.168.56.0/24                                       enp0s8         1024
192.168.56.212   network     RouteStatus   inet4/10.0.2.2//1024                                           1                                                  10.0.2.2     enp0s3         1024
192.168.56.212   network     RouteStatus   inet4/10.244.0.0/10.244.0.0/24/0                               1         10.244.0.0/24                            10.244.0.0   flannel.1      0
192.168.56.212   network     RouteStatus   inet4/10.244.1.0/10.244.1.0/24/0                               1         10.244.1.0/24                            10.244.1.0   flannel.1      0
192.168.56.212   network     RouteStatus   inet4/10.244.2.0/10.244.2.0/24/0                               1         10.244.2.0/24                            10.244.2.0   flannel.1      0
192.168.56.212   network     RouteStatus   inet4/10.244.3.0/10.244.3.0/24/0                               1         10.244.3.0/24                            10.244.3.0   flannel.1      0
192.168.56.212   network     RouteStatus   inet4/10.244.4.0/10.244.4.0/24/0                               1         10.244.4.0/24                            10.244.4.0   flannel.1      0
192.168.56.212   network     RouteStatus   local/cni0/inet6//fe80::/128/0                                 1         fe80::/128                                            cni0           0
192.168.56.212   network     RouteStatus   local/cni0/inet6//fe80::1cb1:9aff:fe81:931b/128/0              1         fe80::1cb1:9aff:fe81:931b/128                         cni0           0
192.168.56.212   network     RouteStatus   local/cni0/inet6//ff00::/8/256                                 4         ff00::/8                                              cni0           256
192.168.56.212   network     RouteStatus   local/enp0s3/inet6//fd17:625c:f037:2::/128/0                   1         fd17:625c:f037:2::/128                                enp0s3         0
192.168.56.212   network     RouteStatus   local/enp0s3/inet6//fd17:625c:f037:2:a00:27ff:fe60:3f3/128/0   1         fd17:625c:f037:2:a00:27ff:fe60:3f3/128                enp0s3         0
192.168.56.212   network     RouteStatus   local/enp0s3/inet6//fe80::/128/0                               1         fe80::/128                                            enp0s3         0
192.168.56.212   network     RouteStatus   local/enp0s3/inet6//fe80::a00:27ff:fe60:3f3/128/0              1         fe80::a00:27ff:fe60:3f3/128                           enp0s3         0
192.168.56.212   network     RouteStatus   local/enp0s3/inet6//ff00::/8/256                               1         ff00::/8                                              enp0s3         256
192.168.56.212   network     RouteStatus   local/enp0s8/inet6//fe80::/128/0                               1         fe80::/128                                            enp0s8         0
192.168.56.212   network     RouteStatus   local/enp0s8/inet6//fe80::a00:27ff:fe5a:d21d/128/0             1         fe80::a00:27ff:fe5a:d21d/128                          enp0s8         0
192.168.56.212   network     RouteStatus   local/enp0s8/inet6//ff00::/8/256                               1         ff00::/8                                              enp0s8         256
192.168.56.212   network     RouteStatus   local/flannel.1/inet6//fe80::/128/0                            1         fe80::/128                                            flannel.1      0
192.168.56.212   network     RouteStatus   local/flannel.1/inet6//fe80::7407:51ff:feb0:be4b/128/0         1         fe80::7407:51ff:feb0:be4b/128                         flannel.1      0
192.168.56.212   network     RouteStatus   local/flannel.1/inet6//ff00::/8/256                            1         ff00::/8                                              flannel.1      256
192.168.56.212   network     RouteStatus   local/inet4//10.0.2.15/32/0                                    1         10.0.2.15/32                                          enp0s3         0
192.168.56.212   network     RouteStatus   local/inet4//10.0.2.255/32/0                                   1         10.0.2.255/32                                         enp0s3         0
192.168.56.212   network     RouteStatus   local/inet4//10.244.5.0/32/0                                   1         10.244.5.0/32                                         flannel.1      0
192.168.56.212   network     RouteStatus   local/inet4//10.244.5.1/32/0                                   1         10.244.5.1/32                                         cni0           0
192.168.56.212   network     RouteStatus   local/inet4//10.244.5.255/32/0                                 3         10.244.5.255/32                                       cni0           0
192.168.56.212   network     RouteStatus   local/inet4//127.0.0.0/8/0                                     1         127.0.0.0/8                                           lo             0
192.168.56.212   network     RouteStatus   local/inet4//127.0.0.1/32/0                                    1         127.0.0.1/32                                          lo             0
192.168.56.212   network     RouteStatus   local/inet4//127.255.255.255/32/0                              1         127.255.255.255/32                                    lo             0
192.168.56.212   network     RouteStatus   local/inet4//169.254.116.108/32/0                              1         169.254.116.108/32                                    lo             0
192.168.56.212   network     RouteStatus   local/inet4//192.168.56.212/32/0                               1         192.168.56.212/32                                     enp0s8         0
192.168.56.212   network     RouteStatus   local/inet4//192.168.56.255/32/0                               1         192.168.56.255/32                                     enp0s8         0
192.168.56.212   network     RouteStatus   local/lo/inet6//::1/128/0                                      1         ::1/128                                               lo             0
192.168.56.212   network     RouteStatus   local/veth0f0c7a11/inet6//fe80::/128/0                         1         fe80::/128                                            veth0f0c7a11   0
192.168.56.212   network     RouteStatus   local/veth0f0c7a11/inet6//fe80::fccf:4fff:fee5:eab0/128/0      1         fe80::fccf:4fff:fee5:eab0/128                         veth0f0c7a11   0
192.168.56.212   network     RouteStatus   local/veth0f0c7a11/inet6//ff00::/8/256                         1         ff00::/8                                              veth0f0c7a11   256
192.168.56.212   network     RouteStatus   local/veth4d385c78/inet6//fe80::/128/0                         1         fe80::/128                                            veth4d385c78   0
192.168.56.212   network     RouteStatus   local/veth4d385c78/inet6//fe80::2ca8:afff:fe82:7b27/128/0      1         fe80::2ca8:afff:fe82:7b27/128                         veth4d385c78   0
192.168.56.212   network     RouteStatus   local/veth4d385c78/inet6//ff00::/8/256                         1         ff00::/8                                              veth4d385c78   256
192.168.56.212   network     RouteStatus   local/vethc2dc4250/inet6//fe80::/128/0                         1         fe80::/128                                            vethc2dc4250   0
192.168.56.212   network     RouteStatus   local/vethc2dc4250/inet6//fe80::9c4b:84ff:feae:80d2/128/0      1         fe80::9c4b:84ff:feae:80d2/128                         vethc2dc4250   0
192.168.56.212   network     RouteStatus   local/vethc2dc4250/inet6//ff00::/8/256                         1         ff00::/8                                              vethc2dc4250   256
192.168.56.212   network     RouteStatus   local/vethf8727e86/inet6//fe80::/128/0                         1         fe80::/128                                            vethf8727e86   0
192.168.56.212   network     RouteStatus   local/vethf8727e86/inet6//fe80::70fd:6dff:feb8:9c81/128/0      1         fe80::70fd:6dff:feb8:9c81/128                         vethf8727e86   0
192.168.56.212   network     RouteStatus   local/vethf8727e86/inet6//ff00::/8/256                         1         ff00::/8                                              vethf8727e86   256
192.168.56.212   network     RouteStatus   veth0f0c7a11/inet6//fe80::/64/256                              1         fe80::/64                                             veth0f0c7a11   256
192.168.56.212   network     RouteStatus   veth4d385c78/inet6//fe80::/64/256                              1         fe80::/64                                             veth4d385c78   256
192.168.56.212   network     RouteStatus   vethc2dc4250/inet6//fe80::/64/256                              1         fe80::/64                                             vethc2dc4250   256
192.168.56.212   network     RouteStatus   vethf8727e86/inet6//fe80::/64/256                              1         fe80::/64                                             vethf8727e86   256
```
