# Mini Cloud

[![CI](https://github.com/Gilianym/mini-cloud-lab/actions/workflows/ci.yaml/badge.svg)](https://github.com/Gilianym/mini-cloud-lab/actions/workflows/ci.yaml)

Laboratorio personal en el que construyo y opero, paso a paso, una pequeña plataforma **Kubernetes** privada: desde crear las máquinas hasta recuperar los datos después de un fallo.

El objetivo no es solo levantar un servidor, sino recorrer el ciclo completo de una plataforma: diseñar, provisionar, configurar, desplegar, monitorizar, hacer copias, recuperar y escalar.

## De Hetzner a un laboratorio en casa

Al principio la plataforma iba a estar en **Hetzner**. Al calcular lo que costaba cada mes mantener varios nodos encendidos, decidí cambiar a **Proxmox** y montar un laboratorio en casa.

- **Lo que gano:** puedo practicar con varios nodos, romperlos y recrearlos sin pagar una cuota mensual por servidor.
- **Lo que pierdo:** la plataforma no está expuesta a Internet y todo depende de un único equipo físico.

Lo aprendido se puede trasladar a un proveedor cloud: cambiarían sobre todo el *provider* de Terraform y la parte de red.

## Arquitectura

```text
   Terraform ──► 3 VMs en Proxmox ──► Ansible (firewall + k3s)
                                          │
                                          ▼
 ┌───────────────────────── Clúster k3s ─────────────────────────┐
 │  cp   Control plane     API de Kubernetes                     │
 │  w1   Worker 1          Entrada web (Traefik, HTTPS)          │
 │  w2   Worker 2          PostgreSQL con volumen persistente    │
 │                                                               │
 │  Argo CD · Prometheus · Grafana · Alertmanager                │
 └───────────────────────────────▲───────────────────────────────┘
                                 │ sincroniza
                        Repositorio Git (k8s/)
```

## Qué incluye

| Sprint | Qué se construyó | Herramientas |
|---|---|---|
| 1. Infraestructura | Tres VMs, firewall por rol y clúster k3s | Terraform, cloud-init, Ansible |
| 2. Aplicación y HTTPS | Adminer conectado a PostgreSQL, publicado por HTTPS con certificado autofirmado | Kubernetes, Traefik |
| 3. Despliegue continuo | Cada `push` se aplica solo y los cambios manuales se revierten (GitOps) | Argo CD |
| 4. Observabilidad | Health checks, métricas y una alerta propia | Prometheus, Grafana, Alertmanager |
| 5. Copias y recuperación | Copia diaria de la base de datos y restauración probada | CronJob, `pg_dump` |
| 6. Escalado | Varias réplicas con balanceo y autoescalado de 1 a 5 réplicas en una prueba de carga | HPA |

## Estructura del repositorio

```text
terraform/        Máquinas virtuales en Proxmox
ansible/          Firewall e instalación de k3s
k8s/              Aplicación, base de datos, Ingress, alertas y copias
argocd/           Stack de monitorización gestionado por Argo CD
docs/             Bitácora técnica: pasos, problemas y decisiones
arquitectura.md   Diseño inicial y alternativas valoradas
```

## Cómo reproducirlo

Hace falta un nodo Proxmox con una plantilla de Ubuntu 24.04 y un fichero `terraform/terraform.tfvars` con tus propios valores (las variables están en `terraform/variables.tf`).

```bash
# 1. Crear las máquinas (desde terraform/)
terraform init
terraform apply

# 2. Configurar los nodos (desde ansible/)
ansible-playbook firewall.yml
ansible-playbook k3s.yml
```

El resto de los pasos (base de datos, HTTPS, Argo CD, monitorización y copias) está explicado en [docs/documentation.md](docs/documentation.md).

## Principios

- **Reproducible:** la infraestructura se define como código.
- **Automatizado:** Git es la fuente de verdad de lo que se despliega.
- **Mínima exposición:** solo se abren los puertos necesarios y la base de datos no es accesible desde fuera.
- **Sin secretos en el repositorio:** solo se versionan plantillas de ejemplo.
- **Decisiones justificadas:** cada elección está documentada junto a sus alternativas.

## Próximos pasos

- CI (tests y build) cuando la plataforma aloje una aplicación propia.
- Copia externa automática de los backups.
- Control plane redundante y almacenamiento distribuido.
- Trasladar lo aprendido a un proveedor cloud.
