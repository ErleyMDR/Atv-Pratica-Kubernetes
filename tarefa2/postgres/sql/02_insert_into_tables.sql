INSERT INTO cadeira (id, nome, sigla, semestre, ativa)
VALUES (
    '11111111-1111-1111-1111-111111111111',
    'Sistemas Distribuídos',
    'SD',
    '2026.2',
    TRUE
)
ON CONFLICT (id) DO NOTHING;

INSERT INTO trabalho (id, nome, tipo, descricao, cadeira_id)
SELECT
    '22222222-2222-2222-2222-222222222222',
    'Trabalho Prático Sistemas Distribuídos 2026.2',
    'Prático / Cluster Kubernetes',
    'Criar e implementar uma rede Kubernetes usando virtualização (VirtualBox/VMware/QEMU) com Talos Linux em computador desktop mediano (i5, 8 GB RAM). Entregáveis: Apostila, Código dos exemplos e Apresentação.',
    '11111111-1111-1111-1111-111111111111'
WHERE NOT EXISTS (
    SELECT 1 FROM trabalho WHERE id = '22222222-2222-2222-2222-222222222222'
);

INSERT INTO tarefa (id, numero, descricao, trabalho_id, concluida, concluida_em)
VALUES
(
    '33333333-3333-3333-3333-333333333300',
    0,
    'Fundamentos e Bootstrap (Obrigatório): Control Plane, etcd, API Server e kubeconfig. Cenários Single-Node e HA (3 Control Planes + 3 Workers) com Talos Linux, remoção de taint, talosctl gen config/apply-config/bootstrap/kubeconfig e validação com kubectl get nodes.',
    '22222222-2222-2222-2222-222222222222',
    TRUE,
    CURRENT_TIMESTAMP
),
(
    '33333333-3333-3333-3333-333333333301',
    1,
    'Carga de Trabalho Básica (aplicação web): Pods, Deployments, ReplicaSets e Self-Healing. Criar Deployment Nginx/Apache escalado para 3 réplicas, forçar falha no nó VM, observar talosctl logs/dmesg e analisar métricas/estado com talosctl containers e talosctl service.',
    '22222222-2222-2222-2222-222222222222',
    TRUE,
    CURRENT_TIMESTAMP
),
(
    '33333333-3333-3333-3333-333333333302',
    2,
    'Configurações, Segredos e Persistência de Dados: ConfigMaps, Secrets, Volumes e Storage Classes (CSI). Configurar driver de armazenamento padrão do Talos Linux, criar PVC anexado ao MySQL/Postgres, simular exclusão do Pod e verificar persistência dos dados.',
    '22222222-2222-2222-2222-222222222222',
    FALSE,
    NULL
),
(
    '33333333-3333-3333-3333-333333333303',
    3,
    'Redes, Serviços e Ingress: Services (ClusterIP, NodePort), Ingress Controller e CNI. Entender CNI nativa (Flannel/Cilium) no Talos, instalar Ingress Controller (NGINX/Traefik) via Helm e mapear rotas HTTP (/api e /web).',
    '22222222-2222-2222-2222-222222222222',
    FALSE,
    NULL
),
(
    '33333333-3333-3333-3333-333333333304',
    4,
    'Manutenção, Upgrades e Imutabilidade do SO: Ciclo de vida do nó, atualização do Kubelet e do Talos Linux sem downtime usando kubectl drain, talosctl upgrade --image <nova-versao> e verificação do reboot imutável.',
    '22222222-2222-2222-2222-222222222222',
    FALSE,
    NULL
)
ON CONFLICT (id) DO NOTHING;