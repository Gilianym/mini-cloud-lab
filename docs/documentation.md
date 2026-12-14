# Implementación — Sprint 1 (bitácora técnica)

> Esta sección documenta **lo que se ha construido realmente** en el Sprint 1, cómo reproducirlo y **los problemas encontrados por el camino con su solución**. El objetivo es que cualquier persona pueda entender las decisiones y recrear el entorno.

## Nota sobre el entorno y el alcance

- **De Hetzner a un laboratorio en casa.** La idea inicial era montar la plataforma sobre servidores de **Hetzner**. Al calcular el coste mensual de mantener varios nodos encendidos, decidí cambiar a **Proxmox VE** en un equipo propio y montar un laboratorio en casa. Lo aprendido (Terraform, cloud-init, Ansible, Kubernetes) se puede trasladar a un proveedor cloud: cambiarían sobre todo el *provider* de Terraform y la parte de red.
- **Se ha adelantado Kubernetes (k3s).** El roadmap situaba Kubernetes en el Sprint 6 ("no es objetivo inicial"). Se ha tomado la **decisión consciente** de usar **k3s** ya en el Sprint 1 como *runtime* de aplicaciones, por valor didáctico. Es un adelanto de complejidad asumido a propósito.

## Estado del Sprint 1

| Objetivo | Solución | Estado |
|---|---|---|
| Diseño de arquitectura | Clúster de 3 nodos (1 control plane + 2 workers) | ✅ |
| Provisionamiento | Terraform + provider `bpg/proxmox` | ✅ |
| Acceso seguro | Llaves SSH (cloud-init) + firewall `ufw` por rol | ✅ |
| Configuración automatizada | Ansible (firewall + instalación de k3s) | ✅ |
| Runtime para ejecutar apps | k3s (clúster de 3 nodos `Ready`) | ✅ |
| Documentación y recreación | Este documento + código IaC versionado | ✅ |

## Arquitectura implementada

```text
                 Internet / LAN
                       │
                       ▼
        ┌──────────────────────────────── Proxmox (nodo pve, 192.168.1.2) ┐
        │   cp  192.168.1.50   Control plane (k3s server)   → API :6443    │
        │   w1  192.168.1.51   Worker 1 (k3s agent)         → Ingress :80/:443
        │   w2  192.168.1.52   Worker 2 (k3s agent)         → BD (sin puertos públicos)
        │                                                                  │
        └──────────────────────────────────────────────────────────────────┘
```

| VM ID | Hostname | IP | Rol | Recursos |
|---|---|---|---|---|
| 100 | `cp` | 192.168.1.50 | Control plane / k3s server | 2 vCPU, 6 GB RAM, 40 GB |
| 101 | `w1` | 192.168.1.51 | Worker / Ingress Traefik | 2 vCPU, 6 GB RAM, 40 GB |
| 102 | `w2` | 192.168.1.52 | Worker / Base de datos | 2 vCPU, 6 GB RAM, 40 GB |
| 9000 | — | — | Plantilla (Ubuntu 24.04 cloud image) | *template* |

> Nota: las VMs empezaron con 2 GB de RAM y 20 GB de disco, y se ampliaron después. Por eso algunos problemas de los sprints siguientes mencionan nodos de 2 GB.

> Nota: el **ID de VM de Proxmox no coincide con el último octeto de la IP** (p. ej. VM 100 = .50). Es irrelevante para el funcionamiento, pero conviene tenerlo presente al diagnosticar (ver problema #10).

## Stack de herramientas

| Capa | Herramienta | Para qué |
|---|---|---|
| Provisionamiento | **Terraform** (`bpg/proxmox`) | Crear las VMs de forma declarativa |
| Arranque inicial | **cloud-init** | Inyectar usuario, llave SSH y paquetes al primer arranque |
| Configuración | **Ansible** (desde WSL) | Firewall e instalación de k3s |
| Runtime | **k3s** (Kubernetes ligero) | Ejecutar aplicaciones en contenedores |

## Fase 1 — Provisionamiento con Terraform

Directorio: `terraform/`

1. **Plantilla base (una vez):** se descargó una *cloud image* de Ubuntu 24.04 y se convirtió en la plantilla `9000` (con disco + unidad de cloud-init + `qemu-guest-agent` habilitado).
2. **Autenticación:** se usa un **API token** de Proxmox (`root@pam!terraform`), no la contraseña, almacenado en `terraform.tfvars` (ignorado por git).
3. **Archivos:**
   - `providers.tf` — provider `bpg/proxmox`, endpoint, `insecure = true` y bloque `ssh` (necesario para subir *snippets*).
   - `variables.tf` — variables (token, contraseña del nodo, llave pública) marcadas `sensitive`.
   - `terraform.tfvars` — valores reales (**no versionado**).
   - `main.tf` — las 3 VMs (clon de la plantilla 9000) + el *snippet* de cloud-init.
4. **cloud-init:** cada VM se personaliza al arrancar con usuario `ubuntu`, la llave SSH pública y la instalación de `qemu-guest-agent`.

Ciclo: `terraform init` → `terraform plan` → `terraform apply`.

## Fase 2 — Configuración con Ansible

Directorio: `ansible/`.

- **Nodo de control:** Ansible se ejecuta desde **WSL (Ubuntu)** sobre Windows, porque Ansible no corre de forma nativa en Windows.
- **Inventario** (`inventory.ini`): grupos por rol — `control_plane`, `worker1`, `worker2`, más grupos agregados `k3s_cluster` y `workers` (`:children`).
- **`ansible.cfg`:** fija el inventario y desactiva `host_key_checking` (aceptable en laboratorio).

### Firewall por rol (`firewall.yml`)

Aplicado con el módulo `community.general.ufw`. Principio: **denegar por defecto, abrir solo lo necesario**.

| Nodo | Reglas | Motivo |
|---|---|---|
| **Todos** | Permitir `22/tcp` (SSH) · Permitir todo el tráfico desde `.50/.51/.52` · política por defecto `deny` | Acceso admin + comunicación interna del clúster k3s |
| **cp** | `6443/tcp` | API de Kubernetes (admin y workers) |
| **w1** | `80/tcp`, `443/tcp` | Ingress Traefik (tráfico web) |
| **w2** | — | La BD solo es accesible **desde dentro** del clúster (regla interna); nunca desde fuera |

> La regla "permitir todo desde las IPs del clúster" es la que mantiene viva la red interna de k3s (flannel VXLAN `8472/udp`, kubelet `10250/tcp`, etc.) sin tener que abrir cada puerto uno a uno.

## Fase 3 — Runtime con k3s (`k3s.yml`)

1. **Hostname único por nodo** (`cp`, `w1`, `w2`) — *imprescindible* (ver problema #9).
2. **Server** en `cp`: instalador oficial (`curl -sfL https://get.k3s.io | sh -`) en modo server; se lee el *node-token*.
3. **Agents** en `w1` y `w2`: mismo instalador con `K3S_URL=https://192.168.1.50:6443` + `K3S_TOKEN` (traído del server vía `hostvars`).
4. **Verificación:** `k3s kubectl get nodes` → los 3 nodos en `Ready`.

```text
NAME   STATUS   ROLES           AGE   VERSION
cp     Ready    control-plane   ...   v1.36.5+k3s1
w1     Ready    <none>          ...   v1.36.5+k3s1
w2     Ready    <none>          ...   v1.36.5+k3s1
```

## Cómo reproducir el entorno desde cero

```bash
# 1. Infraestructura (desde terraform/)
terraform init
terraform apply

# 2. Configuración (desde WSL, en ansible/)
ansible k3s_cluster -m ping            # comprobar conectividad
ansible-playbook firewall.yml          # firewall por rol
ansible-playbook k3s.yml               # hostnames + k3s server + agents

# 3. Verificar
ansible control_plane -b -m command -a "k3s kubectl get nodes"
```

## Bitácora de problemas encontrados y soluciones

> Esta es la parte más instructiva: cada error enseñó un concepto.

**1. Confundir ISO con *cloud image*.**
Se subió una ISO de *Ubuntu Desktop* pensando que servía como plantilla. Una ISO es un **instalador** (requiere instalación manual); para clonar+cloud-init se necesita una ***cloud image*** (`.img`, SO ya instalado). → Solución: usar la cloud image de Ubuntu Server.

**2. `snippets` no habilitado en el almacenamiento.**
Terraform no podía subir el cloud-init. El almacenamiento `local` no admitía contenido `snippets`. → Solución: añadir `snippets` a los tipos de contenido del almacenamiento.

**3. Subida de *snippet* requiere SSH (no solo API).**
Error `unable to authenticate user "" over SSH`. El provider sube los *snippets* por **SSH al nodo**, no por la API. → Solución: añadir un bloque `ssh { username, password }` al provider.

**4. El cloud-init personalizado "pisó" la llave SSH.**
Tras añadir el *snippet* del `qemu-guest-agent`, el SSH dejó de funcionar (`Permission denied (publickey)`). Causa: al definir un `user-data` propio (`cicustom`), Proxmox **ignora** el campo nativo `sshkeys`. → Solución: incluir `ssh_authorized_keys` **dentro** del propio *snippet*.

**5. Variable tipo lista usada como texto.**
`trimspace(var.var_key)` falló (`string required, but have list`). La llave estaba declarada como lista. → Solución: indexar el elemento: `var.var_key[0]`.

**6. cloud-init solo corre en el primer arranque + Terraform no "ve" el cambio.**
Se corrigió el *snippet* pero las VMs seguían sin la llave. Dos causas combinadas: (a) cloud-init solo aplica el *user-data* al primer boot; (b) el `user_data_file_id` no cambia si el **nombre** del archivo es el mismo, aunque cambie su contenido, así que Terraform no recreaba las VMs. → Solución: forzar la recreación con `terraform apply -replace=...`.

**7. Problemas de WSL (nodo de control de Ansible).**
Instalación de WSL con `Wsl/Service/E_UNEXPECTED` y después `ERROR_ALREADY_EXISTS`. → Solución: `wsl --update`, reiniciar Windows, y arrancar la distro ya registrada.

**8. SSH desde Ansible: host key y askpass.**
`Host key verification failed` / `ssh-askpass ... No such file`. Las VMs eran desconocidas para WSL. → Solución: `host_key_checking = False` en `ansible.cfg` (laboratorio).

**9. (El gran bloqueo de k3s) Hostnames idénticos al clonar.**
Las 3 VMs heredaron el hostname `ubuntu` de la plantilla (una incluso lo tenía vacío). Kubernetes **identifica cada nodo por su hostname**, así que colisionaban y solo aparecía **un** nodo `ubuntu`. Además, el guard `creates: /usr/local/bin/k3s` **ocultaba** el fallo: comprobaba si existía el binario, no si el nodo se había unido de verdad. → Solución: poner **hostname único** por nodo (`cp`/`w1`/`w2`) antes de instalar k3s, resetear la capa k3s (scripts `k3s-uninstall.sh`) y reinstalar limpio.

**10. Correlación VM-ID ↔ IP (falsa alarma).**
Durante la verificación del firewall *pareció* que las reglas de `cp` y `w1` estaban cruzadas. En realidad las reglas eran correctas; el error fue asumir que el **ID de VM** se correspondía con una IP concreta. → Lección: verificar siempre correlacionando por la **IP real del nodo**, no por el número de VM.

## Decisiones técnicas justificadas

| Decisión | Alternativa | Por qué |
|---|---|---|
| Provider `bpg/proxmox` | `Telmate/proxmox` | Mejor mantenido y documentado |
| API token (no contraseña) | Contraseña de root en la config | Revocable y evita exponer la contraseña |
| Enfoque "clonar plantilla" | Descargar la imagen en cada `apply` | Más rápido y repetible; una sola descarga |
| `ufw` por rol | Firewall de Proxmox | Ansible configura el SO del guest de forma natural |
| k3s | Kubernetes "full" | Ligero, un binario, ideal para VMs pequeñas |
| Permitir todo entre nodos | Abrir puerto a puerto (flannel, kubelet…) | Más robusto y simple; la BD queda igualmente privada |

## Seguridad y secretos

- **No se versiona ningún secreto.** `.gitignore` excluye `*.tfvars`, `.terraform/` y `*.tfstate*`.
- El **API token**, la **contraseña del nodo** y el **token de k3s** no aparecen en el repositorio (variables / `hostvars` / `no_log: true`).
- La base de datos (w2) no expone ningún puerto a la red externa.

## Mejoras pendientes / próximos pasos

- Usar `--node-name` o fijar el hostname en cloud-init para que la unicidad no dependa de un paso posterior.
- **Sprint 2:** desplegar una aplicación real, exponerla por el Ingress y añadir dominio + HTTPS. ✅ **Completado** — ver sección siguiente.

---

# Implementación — Sprint 2 (bitácora técnica)

> Sobre la infraestructura del Sprint 1 (clúster k3s de 3 nodos) se despliega una **aplicación real conectada a una base de datos**, se expone por un **dominio** y se protege con **HTTPS**. Como en el Sprint 1, se documentan los problemas encontrados con su solución.

## Objetivo y alcance del Sprint 2

Desplegar, usando solo manifiestos de Kubernetes versionados en el repo:

- Una **base de datos** PostgreSQL con **almacenamiento persistente**, fijada al worker 2.
- Una **aplicación demo** (Adminer) que se **conecta a la BD** a través del DNS interno del clúster.
- Exposición al exterior por **dominio** (nip.io) mediante el **Ingress** (Traefik, ya incluido en k3s).
- **HTTPS** con certificado **self-signed**.

## Estado del Sprint 2

| Objetivo | Solución | Estado |
|---|---|---|
| Acceso cómodo al clúster | `kubectl` en WSL con el `kubeconfig` del control plane | ✅ |
| Base de datos | PostgreSQL 16 (Deployment + Secret + PVC `local-path`) en w2 | ✅ |
| Aplicación demo | Adminer (Deployment + Service) conectada a Postgres por DNS interno | ✅ |
| Exposición por dominio | Ingress Traefik + dominio `nip.io` | ✅ |
| HTTPS | Certificado self-signed en un Secret `tls`, terminado por Traefik | ✅ |
| Reproducibilidad | Manifiestos YAML versionados en `k8s/` | ✅ |

## Arquitectura de la aplicación

```text
  Navegador
     │  https://adminer.192.168.1.51.nip.io
     ▼
  worker1 (.51)  :443 ── Traefik (Ingress Controller de k3s)
     │  [lee el Ingress: host → Service]   [termina TLS con el Secret adminer-tls]
     ▼
  Service adminer :8080 ──► Pod Adminer  (cualquier worker)
                                │  se conecta a "postgres:5432" (DNS interno)
                                ▼
                        Service postgres :5432 ──► Pod PostgreSQL (fijado a w2)
                                                         │
                                                         ▼
                                                   PVC local-path (disco en w2)
```

Piezas clave de Kubernetes usadas:

| Objeto | Función en este sprint |
|---|---|
| **Deployment** | Define los pods (Postgres y Adminer): imagen, réplicas, dónde corren |
| **Service** (ClusterIP) | Nombre DNS interno estable (`postgres`, `adminer`) independiente de la IP cambiante del pod |
| **Secret** (`Opaque`) | Credenciales de la BD, fuera del manifiesto del Deployment |
| **Secret** (`tls`) | Certificado + clave privada para HTTPS |
| **PersistentVolumeClaim** | "Petición de disco" servida por el aprovisionador `local-path` de k3s |
| **Ingress** | Regla host→Service que Traefik ejecuta para exponer la app |

## Fase 0 — kubectl desde WSL

Hasta el Sprint 1 se operaba el clúster por SSH (`k3s kubectl ...`). Para trabajar con manifiestos se instaló **`kubectl` en WSL** apuntando al clúster:

1. Instalar el binario `kubectl`.
2. Traer el `kubeconfig` del control plane: `ssh ubuntu@192.168.1.50 "cat /etc/rancher/k3s/k3s.yaml" > ~/.kube/config` (legible gracias a `--write-kubeconfig-mode 644` del Sprint 1).
3. Cambiar la URL del servidor de `127.0.0.1` a la IP real del control plane (`192.168.1.50`).
4. `chmod 600 ~/.kube/config` y **no versionarlo** (contiene credenciales de admin).

## Fase 1 — PostgreSQL en el worker 2

Manifiesto: `k8s/postgres.yaml` (PVC + Deployment + Service). El Secret se crea aparte a partir de la plantilla `k8s/postgres-secret.example`.

- **Fijado a w2** con `nodeSelector: role=database` (previa etiqueta: `kubectl label node w2 role=database`).
- **Volumen persistente:** PVC de 2 GiB sobre el `StorageClass` `local-path` (el disco vive físicamente en w2, donde corre el pod).
- **Credenciales** (`POSTGRES_USER`/`PASSWORD`/`DB`) en un **Secret**, inyectadas con `envFrom`.
- El Service `postgres` (ClusterIP) da un nombre DNS interno estable; **no expone ningún puerto al exterior** (la BD queda privada, como exige la arquitectura).

## Fase 2 — Aplicación Adminer conectada a la BD

Manifiesto: `k8s/adminer.yaml` (Deployment + Service).

- App *stateless* (sin volumen ni Secret): puede correr en cualquier worker.
- Se conecta a la base de datos usando el **nombre del Service** (`postgres`), no una IP — demostración del **DNS interno** de Kubernetes.
- Prueba previa con `kubectl port-forward svc/adminer 8080:8080` antes de exponerla: se verificó el login contra `appdb`.

## Fase 3 — Exposición por Ingress (HTTP)

Manifiesto: `k8s/ingress.yaml`.

- **Dominio:** `adminer.192.168.1.51.nip.io`. **nip.io** resuelve `*.<IP>.nip.io` a esa IP sin registrar nada; se usa la IP del worker 1 porque es donde el firewall abre 80/443 y donde entra Traefik.
- La regla del Ingress envía `host → Service adminer:8080`. El puerto de **entrada** (80/443) lo gestiona Traefik; en el Ingress solo se declara el **puerto del backend** (8080).

## Fase 4 — HTTPS con certificado self-signed

1. Generar el certificado con OpenSSL (clave `tls.key` + certificado `tls.crt`), con el dominio en el **SAN** (`subjectAltName`), no solo en el CN.
2. Cargarlo en el clúster como Secret TLS: `kubectl create secret tls adminer-tls --cert=tls.crt --key=tls.key`.
3. Añadir un bloque `tls:` al Ingress referenciando `secretName: adminer-tls`.
4. Traefik termina TLS y sirve `https://`. El navegador muestra aviso de "no seguro" **por diseño** (certificado autofirmado, sin CA de confianza): el tráfico va cifrado, pero el emisor no es verificable. En un entorno público se sustituiría por Let's Encrypt.

## Cómo reproducir el Sprint 2 desde cero

```bash
# Requisito: clúster del Sprint 1 operativo y kubectl configurado en WSL

# 1. Etiquetar el nodo de base de datos
kubectl label node w2 role=database

# 2. Crear el Secret (plantilla: k8s/postgres-secret.example) y desplegar la base de datos y la app
kubectl create secret generic postgres-secret \
  --from-literal=POSTGRES_USER=appuser \
  --from-literal=POSTGRES_PASSWORD='<CONTRASEÑA>' \
  --from-literal=POSTGRES_DB=appdb
kubectl apply -f k8s/postgres.yaml
kubectl apply -f k8s/adminer.yaml

# 3. Certificado self-signed + Secret TLS
openssl req -x509 -nodes -newkey rsa:2048 -keyout tls.key -out tls.crt -days 365 \
  -subj "/CN=adminer.192.168.1.51.nip.io" \
  -addext "subjectAltName=DNS:adminer.192.168.1.51.nip.io"
kubectl create secret tls adminer-tls --cert=tls.crt --key=tls.key

# 4. Exponer por Ingress + HTTPS
kubectl apply -f k8s/ingress.yaml

# 5. Verificar
kubectl get pods -o wide        # postgres en w2 (Running), adminer (Running)
kubectl get ingress             # host y dirección
# navegador: https://adminer.192.168.1.51.nip.io  (aceptar el aviso del self-signed)
```

## Bitácora de problemas encontrados y soluciones

**1. Host key SSH cambiada tras recrear las VMs.**
`REMOTE HOST IDENTIFICATION HAS CHANGED!` al traer el `kubeconfig`. Las VMs se habían recreado (`terraform apply -replace`) y tenían clave de host nueva; WSL guardaba la antigua. → Solución: `ssh-keygen -R 192.168.1.50` y reconectar.

**2. `kubectl` apuntaba a `127.0.0.1:6443` (connection refused).**
El `kubeconfig` trae la API como `127.0.0.1`, válido solo dentro del control plane. → Solución: `sed` para cambiarla a `192.168.1.50`. Importante el **orden**: copiar primero, editar después (si se recopia después del `sed`, se revierte).

**3. `storage: 2048` en el PVC (sin unidad).**
En Kubernetes un número sin unidad son **bytes**: 2048 = 2 KB, no 2 GB. → Solución: `storage: 2Gi`.

**4. `image: docker` en el Deployment.**
Docker es el motor de contenedores, no una imagen ejecutable. → Solución: imagen oficial con versión fijada, `postgres:16` (reproducibilidad; nunca `latest`).

**5. `mountPath` incorrecto para Postgres.**
La imagen guarda datos en `/var/lib/postgresql/data`; se había puesto `/var/lib/postgresql`. → Solución: usar la ruta `.../data` con `subPath: pgdata` (evita el error de "directory not empty" por `lost+found`).

**6. Nombre de Service con mayúscula (`Adminer`).**
Los nombres en Kubernetes son sensibles a mayúsculas y deben ir en minúscula (regla DNS-1123); no encontraba el Service. → Solución: `name: adminer`.

**7. Puerto del backend confundido con el de entrada (`443` vs `8080`).**
En el Ingress se puso `port.number: 443` creyendo que era el puerto del usuario. Ese campo es el **puerto del Service de destino** (Adminer escucha en 8080); el 80/443 de entrada lo gestiona Traefik. → Solución: `number: 8080`.

**8. `spec:` duplicado al añadir el bloque TLS.**
Se pegó el bloque `tls` como un segundo `spec`, con indentación errónea. Un Ingress tiene **un solo** `spec`; `ingressClassName`, `tls` y `rules` cuelgan de él al mismo nivel. → Solución: un único `spec` bien indentado (YAML es estricto con la sangría).

**9. "No sale el candado" (no era un error).**
Con el self-signed el navegador marca "no es seguro" y tacha `https`. Se interpretó como fallo, pero es el **comportamiento esperado**: la conexión está cifrada; lo único que falta es una CA de confianza que avale el certificado. → Lección: self-signed = HTTPS real + aviso; el candado limpio exige una CA (Let's Encrypt).

## Decisiones técnicas justificadas

| Decisión | Alternativa | Por qué |
|---|---|---|
| Adminer como app demo | App propia a medida | Imagen lista, *stateless*, demuestra visualmente app↔BD sin desarrollar nada |
| PostgreSQL en el clúster | BD gestionada externa | Objetivo didáctico: aprender PVC, Secrets y `nodeSelector` |
| `nodeSelector` por etiqueta | Fijar por IP/nodo concreto | Forma idiomática de Kubernetes; desacopla la intención ("rol BD") del nodo físico |
| `local-path` (k3s) | Longhorn / NFS / almacenamiento en red | Incluido de serie, suficiente para una réplica única en laboratorio |
| nip.io + self-signed | Dominio público + Let's Encrypt | Sin dominio ni IP pública; enseña el **mismo** mecanismo (cert→Secret→Ingress) en local |
| Secret TLS por comando | Secret declarativo en YAML | Evita meter la clave privada (codificada) en el repo |

## Seguridad y secretos (Sprint 2)

- La **contraseña de la BD** vive en un Secret de Kubernetes, no en el manifiesto del Deployment.
- La **clave privada TLS** (`tls.key`) se genera en `/tmp` y **no se versiona**; el certificado se regenera con un comando.
- El `kubeconfig` (credenciales de admin del clúster) **no se versiona**.
- La base de datos **no expone puertos al exterior**: solo accesible dentro del clúster (Service ClusterIP + firewall de w2 sin 5432 abierto).

## Mejoras pendientes / próximos pasos

- **Certificado de confianza:** sustituir el self-signed por **cert-manager + Let's Encrypt** cuando haya dominio público (eliminaría el aviso del navegador).
- **Redirección HTTP→HTTPS** explícita (Traefik ya la aplica en este entorno).
- **Sprint 3 (CI/CD):** automatizar build y despliegue de los manifiestos. ✅ **Completado** (parte CD) — ver sección siguiente.

---

# Implementación — Sprint 3 (bitácora técnica)

> Se automatiza el **despliegue** de la plataforma con un enfoque **GitOps**: el clúster se mantiene sincronizado solo con lo que diga el repositorio de Git. Como en los sprints anteriores, se documentan las decisiones y los problemas encontrados.

## Objetivo y alcance del Sprint 3

El roadmap define el Sprint 3 como el ciclo `push → tests → build → deploy`. En **este** montaje concreto hay dos condicionantes que delimitan el alcance:

1. **El clúster es privado** (red doméstica `192.168.1.x`, sin IP pública). Un *runner* de CI en la nube no puede conectarse a él para desplegar. → Esto obliga al **modelo pull (GitOps)**: un agente *dentro* del clúster vigila Git y aplica los cambios, sin necesidad de abrir nada hacia fuera.
2. **No hay aplicación propia todavía** (se usa Adminer, una imagen de terceros). Las fases **Tests** y **Build** necesitan código propio que probar y empaquetar. → Se implementa la parte **CD** (despliegue continuo) y se deja la parte **CI** (test+build) documentada para cuando exista una app propia.

> Traducción: en este sprint **push = deploy automático**. El test/build llegará con una app propia (p. ej. en las pruebas futuras sobre AWS).

## Estado del Sprint 3

| Objetivo | Solución | Estado |
|---|---|---|
| Agente GitOps | Argo CD instalado en el clúster | ✅ |
| Conexión repo → clúster | Repo privado conectado con PAT + `Application` de Argo CD | ✅ |
| Despliegue continuo | Auto-Sync + Self-Heal activados (`push` = deploy) | ✅ |
| CI (tests + build) | Diferido hasta tener app propia | ⏸️ Pendiente (justificado) |

## Modelo elegido: GitOps (pull) con Argo CD

```text
   Tú editas un manifiesto   ──►   git push a GitHub
                                        │
                                        ▼
            ┌──────────────── clúster k3s ────────────────┐
            │  Argo CD (agente GitOps)                      │
            │   1. vigila el repo (carpeta k8s/)            │
            │   2. compara: Git (deseado) vs clúster (real) │
            │   3. sincroniza si difieren                   │
            └───────────────────────────────────────────────┘
```

- **Push** (GitHub Actions + *runner* propio) vs **Pull** (Argo CD): se eligió **pull** porque no expone la red privada y es el estándar actual para clústeres privados; además Argo CD aporta una **UI web** para ver el estado (didáctico).
- Dos "semáforos" independientes en Argo CD: **Health** (¿los recursos funcionan?) y **Sync** (¿el clúster coincide con Git?).

## Fase 1 — Instalar Argo CD

```bash
kubectl create namespace argocd
kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
```

- El componente opcional `argocd-applicationset-controller` entraba en `CrashLoopBackOff` por falta de recursos (nodos de 2 GB). Como no se usa (sirve para generar muchas Applications por plantilla, y aquí solo hay una), se **escaló a 0 réplicas** para ahorrar recursos.
- Acceso a la UI mediante `kubectl port-forward svc/argocd-server -n argocd 8080:443` + contraseña inicial del Secret `argocd-initial-admin-secret` (usuario `admin`).

## Fase 2 — Conectar el repo y crear la Application

1. **Repo privado → PAT:** GitHub no acepta contraseña para `git`; se usa un *Personal Access Token* (scope `repo`), tanto para Argo CD como para los `push`.
2. **Preparación clave:** Argo CD aplica **todos** los `.yaml` de la ruta. La plantilla `postgres-secret.example.yaml` era un `Secret` llamado `postgres-secret` con un valor de ejemplo; de aplicarse, **machacaría el Secret real** y rompería la BD. → Se renombró a `postgres-secret.example` (sin `.yaml`) para que Argo CD la ignore. El Secret real, al estar en `.gitignore`, nunca llega a GitHub, así que Argo CD tampoco lo ve.
3. **Application** (`mini-cloud`): origen = repo + `revision: HEAD` + `path: k8s`; destino = `in-cluster` / namespace `default`; política de sync **Manual** al principio.
4. Argo CD **adoptó** los recursos ya existentes (desplegados a mano en el Sprint 2) sin duplicarlos; primer `Sync` manual → `Synced` + `Healthy`.

## Fase 3 — Bucle GitOps y Auto-Sync

- **Prueba del bucle:** se cambió `replicas` de Adminer en Git y, tras `push`, Argo CD pasó a `OutOfSync`; al sincronizar apareció/desapareció el pod. Se demostró que **tocar Git modifica el clúster**.
- **Auto-Sync + Self-Heal activados:** ahora el despliegue es automático (`push` = deploy) y, si alguien cambia algo a mano en el clúster (*drift*), Argo CD lo revierte a lo que dice Git.
- **Prune** (borrar del clúster lo que se borre de Git) se deja a criterio: es potente pero un `git rm` acabaría borrando el recurso real.

## Cómo reproducir el Sprint 3 desde cero

```bash
# Requisito: clúster del Sprint 1-2 operativo y kubectl configurado

# 1. Instalar Argo CD
kubectl create namespace argocd
kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl -n argocd scale deployment argocd-applicationset-controller --replicas=0   # opcional, ahorra recursos

# 2. Acceso a la UI
kubectl port-forward svc/argocd-server -n argocd 8080:443 &
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo

# 3. En la UI: Settings → Repositories → conectar el repo privado (HTTPS + PAT)
# 4. En la UI: New App → path=k8s, dest in-cluster/default, Auto-Sync + Self-Heal
# 5. El Secret real NO está en Git; crearlo aparte:
kubectl create secret generic postgres-secret \
  --from-literal=POSTGRES_USER=appuser \
  --from-literal=POSTGRES_PASSWORD='<CONTRASEÑA>' \
  --from-literal=POSTGRES_DB=appdb
```

## Bitácora de problemas encontrados y soluciones

**1. `git push` pide credenciales y la contraseña no vale.**
GitHub no acepta la contraseña de la cuenta para operaciones git. → Solución: usar un **PAT** (token) como contraseña; opcional `credential.helper store` para no repetirlo.

**2. `argocd-applicationset-controller` en `CrashLoopBackOff`.**
Componente opcional que no respondía a tiempo por falta de recursos en nodos de 2 GB. → Solución: escalarlo a 0 réplicas (no se usa).

**3. Nombre de Application inválido.**
`Invalid value: " mini-cloud"`: un **espacio inicial** incumple la regla RFC 1123 (minúsculas, sin espacios). → Solución: `mini-cloud` sin espacios.

**4. Riesgo: Argo CD habría aplicado la plantilla de ejemplo.**
`postgres-secret.example.yaml` tenía `kind: Secret` con el mismo nombre que el real; Argo CD lo habría aplicado y machacado el Secret. → Solución: renombrarla sin `.yaml` para que Argo CD la ignore.

**5. Orden push ↔ conexión del repo (falsa preocupación).**
Se conectó el repo antes de hacer `push`. → No afecta: conectar el repo solo guarda URL+token; Argo CD lee el contenido actual en cada sync.

## Decisiones técnicas justificadas

| Decisión | Alternativa | Por qué |
|---|---|---|
| GitOps *pull* (Argo CD) | *Push* (GitHub Actions + runner propio) | No expone la red privada; estándar actual; UI para ver el estado |
| Sync Manual → luego Automático | Automático desde el inicio | Ver el proceso antes de automatizarlo (didáctico) |
| `applicationset-controller` a 0 | Dejarlo crasheando | Componente no usado; ahorra recursos en nodos pequeños |
| Secret real fuera de Git (bootstrap manual) | Secret en Git / Sealed Secrets | Simple y seguro para el nivel actual; GitOps no toca el secreto |

## Seguridad y secretos (Sprint 3)

- Acceso a GitHub mediante **PAT** revocable (nunca la contraseña de la cuenta).
- El **Secret real** de la BD vive fuera de Git y fuera de Argo CD (Argo CD lee de GitHub, no del disco).

## Mejoras pendientes / próximos pasos

- **CI (tests + build):** añadir cuando exista una app propia — `Dockerfile`, build de imagen y despliegue de *esa* imagen (encaja con las pruebas futuras sobre AWS).
- **Gestión de secretos GitOps-native:** evaluar *Sealed Secrets* o *External Secrets* para versionar secretos cifrados en vez del bootstrap manual.
- **Exponer Argo CD por Ingress** (con HTTPS) en lugar de `port-forward`.
- **Sprint 4 (Observabilidad):** monitorización, health checks y alertas. ✅ **Completado** — ver sección siguiente.

---

# Implementación — Sprint 4 (bitácora técnica)

> Sobre el clúster gestionado por GitOps (Sprint 3) se añade **observabilidad**: que la plataforma sea capaz de **detectar y avisar de problemas por sí sola**. Como en los sprints anteriores, se documentan los problemas encontrados con su solución. Todo el stack se despliega por el **mismo modelo GitOps** del Sprint 3, de modo que *también la infraestructura de monitorización* es declarativa y reproducible.

## Objetivo y alcance del Sprint 4

El enunciado pide: *monitorización, logs, health checks y alertas para detectar problemas de la plataforma*. El alcance real se articuló en 4 fases, con una decisión consciente de recorte:

- **Health checks** → probes `liveness`/`readiness` nativas de Kubernetes.
- **Métricas** → Prometheus (recolección) + Grafana (dashboards).
- **Alertas** → regla propia evaluada por Prometheus y enrutada por Alertmanager.
- **Logs centralizados** → **descartado a propósito**. Con `kubectl logs <pod>` se cubre la necesidad de logs en este laboratorio; instalar Loki habría añadido consumo de RAM a unas VMs ya justas sin aportar valor didáctico adicional en esta fase. Saber **acotar el alcance con criterio** forma parte del ejercicio.

## Estado del Sprint 4

| Fase | Entregable | Estado |
|------|-----------|--------|
| 1. Health checks | Probes en `adminer` y `postgres` + `strategy: Recreate` en la BD | ✅ |
| 2. Métricas | `kube-prometheus-stack` (Prometheus + Grafana + exporters) vía Argo CD + Helm | ✅ |
| 3. Alertas | `PrometheusRule` propia `PodReiniciandose` → Alertmanager (verificada) | ✅ |
| 4. Logs centralizados | Loki — **descartada** (suficiente `kubectl logs`) | ⬜ (fuera de alcance) |

## Arquitectura de observabilidad

Cuatro "patas", cada una respondiendo a una pregunta distinta:

| Pata | Pregunta | Herramienta |
|------|----------|-------------|
| Health checks | ¿La app está viva y lista? | Kubernetes (probes) |
| Métricas | ¿Cuánta CPU/RAM/disco consume? | Prometheus + Grafana |
| Alertas | ¿Me avisa cuando algo se rompe? | Prometheus (reglas) + Alertmanager |
| Logs | ¿Qué dijo la app antes de fallar? | `kubectl logs` (Loki descartado) |

El stack se instaló como una **segunda Application de Argo CD** (`monitoring`), separada de la app (`mini-cloud`). Así el clúster entero —apps **e** infraestructura de monitorización— se gestiona del mismo modo declarativo.

## Fase 1 — Health checks (probes)

Se añadieron a los contenedores de `k8s/adminer.yaml` y `k8s/postgres.yaml`:

- **`readinessProbe`**: ¿listo para recibir tráfico? Si falla, Kubernetes deja de enrutarle peticiones (no lo reinicia). Hace que el estado `READY 1/1` signifique "la app responde de verdad", no solo "el proceso existe".
- **`livenessProbe`**: ¿sigue vivo? Si falla `failureThreshold` veces seguidas, Kubernetes **reinicia** el pod.
- Adminer (web) → prueba por **`httpGet`** al puerto 8080. Postgres (no-web) → prueba por **`exec`** con `pg_isready -U appuser -d appdb`.
- A Postgres se le añadió **`strategy: { type: Recreate }`** (ver bitácora de problemas).

**Prueba de validación realizada:** se cambió a propósito la `livenessProbe` de Adminer a un puerto falso (`9999`) y se observó la columna `RESTARTS` subir (1→2→3…) hasta `CrashLoopBackOff` — demostrando que el reinicio automático funciona. Luego se revirtió.

## Fase 2 — Métricas con Prometheus + Grafana (GitOps + Helm)

- Se declaró `argocd/monitoring-app.yaml`: una Application de Argo CD cuya *source* no es una carpeta de Git, sino un **chart de Helm** (`kube-prometheus-stack`, versión `93.4.0`) del repo `prometheus-community`.
- *Bootstrap* con `kubectl apply -f argocd/monitoring-app.yaml` (una vez); a partir de ahí Argo CD despliega y mantiene el stack. El manifiesto queda versionado en Git → reproducible.
- Se desplegaron: `prometheus-operator`, `prometheus`, `grafana`, `alertmanager`, `kube-state-metrics` y `node-exporter` (un pod por nodo → las 3 VMs monitorizadas).
- Ajustes aplicados por `helm.values` (ver decisiones): scrapers de componentes de control-plane en `false` (específico de k3s), `retention: 2d` y `requests` de recursos reducidos.
- Acceso a Grafana por `port-forward` (`localhost:3000`), usuario `admin`, contraseña leída del Secret `monitoring-grafana`. Dashboards usados: *Node Exporter / Nodes* y *Kubernetes / Compute Resources / Cluster*.

## Fase 3 — Alertas

- Se escribió una regla propia en `k8s/alertas.yaml` (objeto `PrometheusRule`), desplegada por la app `mini-cloud` (GitOps):
  - Alerta `PodReiniciandose`: `increase(kube_pod_container_status_restarts_total{namespace="default"}[5m]) > 2`, con `for: 1m`.
  - Etiqueta **`release: monitoring`** imprescindible para que el Prometheus del stack la adopte.
- **Validación del pipeline completo:** se volvió a romper Adminer; la alerta pasó por `inactive → pending → firing` y **llegó a Alertmanager**. Verificado **por API en texto** (reproducible, sin depender de capturas):
  - `curl -s http://localhost:9093/api/v2/alerts` devolvió `PodReiniciandose` (y `Watchdog`, la alerta "siempre encendida" que confirma que el pipeline está vivo).
- No se configuró receptor externo (email/Slack) por no requerir credenciales de terceros en el laboratorio; el enrutado hasta Alertmanager queda demostrado.

## Cómo reproducir el Sprint 4 desde cero

```bash
# Requisito: clúster del Sprint 1-3 operativo, kubectl + Argo CD funcionando

# --- Fase 1: health checks ---
# Las probes ya viven en k8s/adminer.yaml y k8s/postgres.yaml.
# Basta con que estén en Git: la app mini-cloud (Argo CD) las aplica sola.

# --- Fase 2: stack de monitorización ---
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm search repo prometheus-community/kube-prometheus-stack   # anotar CHART VERSION
kubectl apply -f argocd/monitoring-app.yaml                   # bootstrap; Argo CD despliega el chart
kubectl get pods -n monitoring                                # esperar a Running

# Acceso a Grafana (túnel + credenciales)
kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80   # -> http://localhost:3000
kubectl get secret -n monitoring monitoring-grafana -o jsonpath="{.data.admin-password}" | base64 -d; echo

# --- Fase 3: alertas ---
# La regla vive en k8s/alertas.yaml -> la despliega la app mini-cloud.
# Verificación por API:
kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090:9090   # Prometheus
kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-alertmanager 9093:9093 # Alertmanager
curl -s http://localhost:9093/api/v2/alerts
```

## Bitácora de problemas encontrados y soluciones

1. **`kubectl apply` manual revertido por Argo CD (la "pelea").** Al aplicar las probes a mano, los pods entraban en un bucle (creándose y terminándose). Causa: Argo CD con **self-heal** detectaba que Git **no** tenía las probes y revertía el cambio. → **Solución / regla de oro:** en GitOps no se aplica nada a mano; se hace `commit` + `push` y Argo CD aplica. Git es la única fuente de verdad. *(El aprendizaje más valioso del sprint.)*
2. **Postgres no se actualizaba (volumen bloqueado).** Con un PVC `ReadWriteOnce` y la estrategia por defecto `RollingUpdate`, el pod nuevo intentaba montar el disco antes de que el viejo lo soltara → bloqueo. → **Solución:** `strategy: { type: Recreate }` en el Deployment de la BD (mata el viejo antes de crear el nuevo). Apps sin estado (Adminer) se quedan con `RollingUpdate`.
3. **`volumeMounts` duplicado al copiar.** Un ejemplo con `...` ("aquí va lo tuyo") se copió literal y dejó un bloque inválido. → **Solución:** eliminar el bloque sobrante. (Nota de método: los `...` en un ejemplo indican "continúa lo existente", no se copian.)
4. **El chart de monitorización no sincronizaba.** `kube-prometheus-stack` trae CRDs enormes que superan el límite de la anotación `last-applied-configuration` del *apply* clásico (error `annotations: Too long`). → **Solución:** `syncOptions: [ServerSideApply=true]` en la Application.
5. **Sensores en rojo en k3s.** Prometheus intentaba *scrapear* `kube-controller-manager`, `kube-scheduler`, `kube-proxy` y `etcd` en puertos estándar que k3s no expone → objetivos caídos permanentes. → **Solución:** desactivarlos en `helm.values` (`enabled: false`). *(Gotcha clásico de k3s + kube-prometheus-stack.)*
6. **La `PrometheusRule` no aparecía en Prometheus.** El objeto existía en el namespace `default` y Argo CD estaba `Synced`, pero Prometheus no la mostraba. Causas combinadas: Prometheus **relee** las reglas cada cierto tiempo (no es instantáneo) y la etiqueta **`release: monitoring`** es obligatoria para que las adopte. → **Solución:** etiqueta correcta + esperar la recarga. Verificación final por API, no por la web.

## Decisiones técnicas justificadas

| Decisión | Alternativa | Por qué |
|----------|-------------|---------|
| Monitorización por **Argo CD + Helm** (2ª Application) | `helm install` a mano | Coherencia con el Sprint 3: toda la plataforma (apps + infra) gestionada por GitOps, declarativa y reproducible |
| **`kube-prometheus-stack`** (todo-en-uno) | Montar Prometheus/Grafana por piezas | Trae operator, exporters, dashboards y Alertmanager ya integrados y mantenidos |
| **Recortes de recursos** (`retention: 2d`, `requests` bajos) | Valores por defecto | VMs de laboratorio con RAM limitada; se prioriza que arranque y sea estable |
| **Loki descartado** | Instalar stack de logs | `kubectl logs` cubre la necesidad; se evita sobrecargar las VMs. Acotar alcance con criterio |
| Verificación de alertas **por API/texto** | Solo capturas de pantalla | Reproducible y comprobable por cualquiera, no depende de una captura puntual |
| `strategy: Recreate` **solo en Postgres** | Aplicarlo a todo | Solo las cargas con volumen `RWO` lo necesitan; Adminer mantiene `RollingUpdate` (sin corte de servicio) |

## Seguridad y secretos (Sprint 4)

- Contraseña de admin de Grafana: **generada por el chart** y leída del Secret del clúster (no versionada). En producción se gestionaría con un Secret propio o *External Secrets*.
- Los paneles (Argo CD, Grafana, Prometheus, Alertmanager) se exponen solo por **`port-forward`** local, no publicados a la red.
- No se añadieron credenciales de terceros (email/Slack) al repo para las notificaciones.

## Mejoras pendientes / próximos pasos

- **Logs centralizados (Loki)** si en el futuro el volumen de servicios lo justifica.
- **Notificaciones reales** desde Alertmanager (email/Slack/Telegram) con credenciales gestionadas como secreto.
- **Persistencia de Prometheus** (PVC en vez de `emptyDir`) para no perder métricas al reiniciar.
- **Exponer Grafana/Prometheus por Ingress + HTTPS** en lugar de `port-forward`.
- **Afinar reglas de alerta** propias según lo que se observe en los dashboards.
- **Sprint 5 (Backups + Disaster Recovery):** respaldos automáticos y recuperación ante fallos. ✅ **Completado** — ver sección siguiente.

---

# Implementación — Sprint 5 (bitácora técnica)

> Sobre la plataforma observable (Sprint 4) se diseñan **backups automáticos** y se **demuestra la recuperación** ante distintos tipos de fallo. El principio rector del sprint: *no tienes un backup hasta que has probado restaurarlo*. Como siempre, se documentan los problemas con su solución.

## Objetivo y alcance del Sprint 5

Diseñar respaldos automáticos y demostrar que **datos y servicios se recuperan** ante diferentes fallos. El punto de partida conceptual es reconocer que la plataforma tiene **tres capas** que se protegen de forma distinta:

| Capa | Qué es | Cómo se recupera |
|------|--------|------------------|
| ⚙️ Configuración | Manifiestos (Deployments, Services, Ingress, alertas, Application de monitorización...) | **Ya respaldada en Git** desde el Sprint 3: Argo CD la vuelve a sincronizar |
| 💾 Datos | Contenido de la base de datos `appdb` (disco de w2) | **Backup propio** (`pg_dump`) — Git no los tiene |
| 🖥️ Clúster | Estado interno de k3s (recursos, secretos, identidad) | **Snapshot del datastore** de k3s |

> "Aha" del sprint: la **configuración ya tenía disaster recovery gratis** gracias a GitOps. El esfuerzo real es proteger los **datos**, que es lo único irrecuperable si no se respalda.

## Estado del Sprint 5

| Fase | Entregable | Estado |
|------|-----------|--------|
| 1. DR de configuración | Borrado de recurso recuperado por Argo CD | ✅ Demostrado |
| 2. Backups automáticos de datos | `CronJob` + `pg_dump` → PVC (`k8s/backup-cronjob.yaml`) | ✅ |
| 3. Prueba de restauración | Pérdida de datos real → restauración verificada | ✅ Demostrado |
| 4. Snapshot del clúster | Backup del datastore SQLite de k3s + copia externa | ✅ |
| Extra | Copia de todos los backups **fuera del clúster** | ✅ |

## Matriz de desastres (fallo → mecanismo)

| Tipo de fallo | Mecanismo de recuperación | Estado |
|---------------|---------------------------|--------|
| Borrado accidental de un recurso | Argo CD self-heal desde Git | ✅ Demostrado (Fase 1) |
| Pérdida/corrupción de datos | Restauración desde backup `.sql` | ✅ Demostrado (Fase 3) |
| VM muerta | Terraform + Ansible (Sprint 1) + restaurar datos | 📄 Documentado |
| Clúster perdido por completo | Snapshot k3s + GitOps + restaurar datos | 📄 Documentado |

## Fase 1 — DR de configuración (GitOps)

Se simuló un borrado accidental y se verificó la autorrecuperación:

```bash
kubectl delete deployment adminer      # "el desastre"
kubectl get pods -w                     # Argo CD (self-heal) lo recrea solo desde Git
```

Argo CD detecta que el clúster ya no coincide con Git y **recrea el Deployment sin intervención**. La recuperación fue tan rápida que casi no se percibe el hueco — que es justo el objetivo. No hace falta backup para la configuración: **Git es el backup**.

## Fase 2 — Backups automáticos de datos (`CronJob` + `pg_dump`)

- Manifiesto `k8s/backup-cronjob.yaml` (desplegado por GitOps vía la app `mini-cloud`):
  - Un **`PersistentVolumeClaim`** (`postgres-backup-pvc`, 1Gi) separado del disco de la BD.
  - Un **`CronJob`** (`schedule: "0 3 * * *"`) que lanza un contenedor `postgres:16` ejecutando `pg_dump` contra el Service `postgres` y guardando `appdb-<fecha>.sql` en el PVC.
  - Credenciales tomadas del **mismo Secret** de la BD (`envFrom` + `PGPASSWORD` por `secretKeyRef`); nada de contraseñas en claro.
- Se disparó un backup manual sin esperar al horario:
  ```bash
  kubectl create job --from=cronjob/postgres-backup backup-manual-1
  kubectl logs job/backup-manual-1     # muestra el pg_dump y el fichero .sql generado
  ```

## Fase 3 — Prueba de restauración (la que de verdad importa)

Ciclo completo *tener datos → respaldar → perder → restaurar → verificar*:

```bash
# 1) Datos de verdad
kubectl exec deploy/postgres -- psql -U appuser -d appdb -c \
  "CREATE TABLE clientes (id serial PRIMARY KEY, nombre text); \
   INSERT INTO clientes (nombre) VALUES ('Ana'),('Luis'),('Marta');"

# 2) Backup CON datos (el .sql pasó de 695 B a 2.1K)
kubectl create job --from=cronjob/postgres-backup backup-manual-2

# 3) El desastre
kubectl exec deploy/postgres -- psql -U appuser -d appdb -c "DROP TABLE clientes;"
# SELECT -> ERROR: relation "clientes" does not exist

# 4) El rescate: Job que monta el PVC de backups y reproduce el .sql mas reciente
#    (psql -f sobre el volcado). Ver bloque restore-1.

# 5) Verificacion
kubectl exec deploy/postgres -- psql -U appuser -d appdb -c "SELECT * FROM clientes;"
# -> Ana, Luis, Marta de vuelta
```

El Job de restauración (`restore-1`) usa la imagen `postgres:16`, monta `postgres-backup-pvc` y ejecuta `psql -h postgres ... -f <ultimo .sql>`, recreando tabla, secuencia y filas (`CREATE TABLE`, `COPY 3`). Restauración **verificada en vivo**.

## Fase 4 — Snapshot del clúster k3s + copia externa

- Se determinó (revisando `ansible/k3s.yml`) que k3s se instaló **sin `--cluster-init`** → usa el datastore **SQLite embebido** (no etcd). Por tanto `k3s etcd-snapshot` **no aplica**; el backup es copiar el datastore.
- Snapshot creado en `cp` (empaquetando `db` + `token` + `tls` de `/var/lib/rancher/k3s/server`):
  ```bash
  ssh ubuntu@192.168.1.50
  sudo tar czf /tmp/k3s-snapshot-$(date +%Y%m%d-%H%M%S).tar.gz \
       -C /var/lib/rancher/k3s/server db token tls
  ```
- **Copia externa** de todos los backups (datos + clúster) a disco fuera del clúster:
  ```bash
  scp ubuntu@192.168.1.50:/tmp/k3s-snapshot-*.tar.gz ~/backups-minicloud/
  # ~/backups-minicloud contiene: appdb-*.sql (datos) + k3s-snapshot-*.tar.gz (4.3M, estado)
  ```

### Procedimiento de restauración del clúster (documentado, no ejecutado)

**Rollback en el mismo control plane** (hay que parar k3s para no corromper el SQLite):
```bash
sudo systemctl stop k3s
sudo tar xzf k3s-snapshot-<fecha>.tar.gz -C /var/lib/rancher/k3s/server
sudo systemctl start k3s
```

**Pérdida total (reconstrucción desde cero)** — cada sprint aporta una pieza:
1. Terraform recrea las VMs (Sprint 1).
2. Ansible reinstala k3s + firewall (Sprint 1).
3. Se restaura el snapshot de k3s en `cp`.
4. Argo CD redepliega toda la configuración desde Git (Sprint 3).
5. Se restauran los datos desde el último `.sql` (Fase 3).

## Cómo reproducir el Sprint 5 desde cero

```bash
# Requisito: clúster del Sprint 1-4 operativo con Argo CD

# --- Backups de datos (ya versionado en k8s/backup-cronjob.yaml -> lo aplica mini-cloud) ---
kubectl get cronjob                                          # postgres-backup existe
kubectl create job --from=cronjob/postgres-backup prueba     # backup manual
kubectl logs job/prueba                                      # verificar el .sql

# --- Restauración de datos (Job puntual que monta el PVC y reproduce el ultimo .sql) ---
# (aplicar el Job restore-1 por heredoc; psql -f sobre /backups/<ultimo>.sql)

# --- Copia externa ---
# Pod temporal busybox que monta el PVC + kubectl cp a ~/backups-minicloud

# --- Snapshot del clúster (SQLite) ---
ssh ubuntu@192.168.1.50 'sudo tar czf /tmp/k3s-snap.tar.gz -C /var/lib/rancher/k3s/server db token tls'
scp ubuntu@192.168.1.50:/tmp/k3s-snap.tar.gz ~/backups-minicloud/
```

## Bitácora de problemas encontrados y soluciones

1. **El primer backup pesaba 695 B (BD vacía).** Adminer no crea tablas por sí mismo, así que `appdb` estaba vacía y restaurarla no demostraba nada. → **Solución:** crear datos reales (tabla `clientes`) antes de la prueba; el backup con datos pasó a 2.1K.
2. **Datastore: SQLite, no etcd.** Se intuía usar `k3s etcd-snapshot`, pero el clúster no tiene etcd. → **Solución:** identificar el datastore en `ansible/k3s.yml` (instalación sin `--cluster-init`) y respaldar el fichero SQLite (`db`) + `token` + `tls`.
3. **Restaurar un `.sql` guardado en un PVC.** El volcado vive en el disco de backups, no en el pod de la BD. → **Solución:** un Job dedicado con imagen `postgres:16` que monta el PVC y ejecuta `psql -f`. El `pg_dump` en formato plano se reproduce con `psql` (no `pg_restore`).
4. **Sacar un fichero de un PVC a disco.** Los pods de los Jobs ya habían terminado (no se puede `kubectl cp` de un contenedor parado). → **Solución:** un pod temporal `busybox` que monta el PVC, `kubectl cp` a `~/backups-minicloud`, y borrar el pod.
5. **El backup vivía dentro del clúster.** Un backup en un PVC del propio clúster no es DR real (si el clúster muere, muere con él). → **Solución:** copiar todos los backups fuera del clúster (a disco local) con `kubectl cp` / `scp`.

## Decisiones técnicas justificadas

| Decisión | Alternativa | Por qué |
|----------|-------------|---------|
| **`CronJob` + `pg_dump`** | Velero | Ligero, transparente y didáctico; sin montar almacenamiento de objetos (MinIO/S3), que sobrecargaría las VMs |
| Backup **lógico** (`pg_dump`) | Snapshot de volumen | Portable, legible, independiente del almacenamiento; ideal para una BD pequeña de laboratorio |
| **Copiar backups fuera del clúster** | Dejarlos en el PVC | Un backup debe vivir en un sitio distinto al original para ser DR de verdad |
| **No ejecutar** la restauración de k3s | Probarla en vivo | Implicaría parar el clúster (riesgo); se documenta el procedimiento en su lugar |
| Reutilizar **GitOps** como DR de configuración | Backup aparte de los manifiestos | La configuración ya está en Git; duplicarla sería redundante |

## Seguridad y secretos (Sprint 5)

- El `CronJob`/Job de backup y restauración leen las credenciales del **Secret** existente (`envFrom` + `PGPASSWORD`), nunca en claro en el manifiesto.
- Los volcados `.sql` **no se versionan en Git** (pueden contener datos); se guardan en `~/backups-minicloud`, fuera del repo.
- El snapshot de k3s contiene `token` y `tls` (material sensible); se trata como los demás backups y no se sube al repo.

## Mejoras pendientes / próximos pasos

- **Automatizar la copia externa** (que el propio CronJob empuje el `.sql` a un destino remoto: NFS, S3/MinIO, o el propio Proxmox).
- **Programar snapshots periódicos de k3s** (cron en el host de `cp`) en vez de hacerlos a mano.
- **Rotación y retención** de backups (borrar los más antiguos automáticamente).
- **Probar la restauración completa** en un entorno de usar y tirar (p. ej. VMs desechables con Terraform) para validar el Escenario 2 de principio a fin.
- **Cifrado de los backups** en reposo si contuvieran datos sensibles reales.
- **Sprint 6 (Scaling):** escalado horizontal, balanceo, autoescalado y estudio de evolución. ✅ **Completado** — ver sección siguiente.

---

# Implementación — Sprint 6 (bitácora técnica)

> El enunciado plantea el Sprint 6 como *"cuando la plataforma tenga necesidades reales de escalabilidad, **estudiar** cómo evolucionar la arquitectura"*. Es, por tanto, mitad **práctica** (demostrar los mecanismos de escalado que el lab sí permite) y mitad **estudio de diseño** (trazar el camino hacia HA real, que no es objetivo inicial). Como siempre, se documentan los problemas con su solución.

## Objetivo y alcance del Sprint 6

Entender y **demostrar** los mecanismos de escalado disponibles, y **dejar documentado** el camino de evolución de la arquitectura. Conceptos cubiertos:

| Concepto | Significado | Tratamiento en el lab |
|----------|-------------|-----------------------|
| Escalado vertical | Más CPU/RAM a un mismo pod | Mencionado (`resources`) |
| Escalado horizontal | Más réplicas del mismo pod | ✅ Demostrado (Fase 1) |
| Balanceo de carga | Repartir peticiones entre réplicas | ✅ Demostrado (Fase 1) |
| Autoescalado (HPA) | Añadir/quitar réplicas solo según la carga | ✅ Demostrado (Fase 2) |
| Alta disponibilidad (HA) | Eliminar puntos únicos de fallo | 📄 Estudiado (Fase 3) |

> "Aha" del sprint: escalar no es "poner más máquinas"; es saber **qué** escalar, **cómo** (manual vs automático) y **cuándo** (solo cuando la monitorización del Sprint 4 lo pida). Escalar las apps **sin estado** es fácil; lo difícil y caro es el **estado** (BD, almacenamiento) y el **control plane**.

## Estado del Sprint 6

| Fase | Entregable | Estado |
|------|-----------|--------|
| 1. Escalado horizontal + balanceo | Adminer a 3 réplicas repartidas por nodos; Service con 3 endpoints | ✅ Demostrado |
| 2. Autoescalado (HPA) | HPA 1→5 réplicas bajo carga y vuelta a 1 | ✅ Demostrado (ambos sentidos) |
| 3. Estudio de evolución | Análisis de SPOF + camino de evolución por capas | 📄 Documentado |

## Fase 1 — Escalado horizontal manual + balanceo

- Se subió `replicas: 1 → 3` en `k8s/adminer.yaml` y se desplegó por GitOps (`git push` → Argo CD). *No* se usó `kubectl scale`, que Argo CD revertiría (lección del Sprint 3/4).
- Resultado observado con `kubectl get pods -o wide`: las 3 réplicas repartidas **una por nodo** (`cp`, `w1`, `w2`) → tolerancia a fallos de nodo.
- `kubectl get endpoints adminer` mostró las **3 IPs** detrás del Service: un único nombre DNS (`adminer`) que balancea (round-robin) entre los 3 pods sanos.

## Fase 2 — Autoescalado con HorizontalPodAutoscaler (HPA)

- **Requisito:** k3s incluye `metrics-server` (verificado con `kubectl top nodes`), que alimenta al HPA. El pod objetivo debe declarar `resources.requests.cpu` para que el HPA calcule el porcentaje.
- Se desplegó una app de demostración temporal (`registry.k8s.io/hpa-example`, intensiva en CPU por petición) con su Service y un HPA:
  - `minReplicas: 1`, `maxReplicas: 5`, objetivo `averageUtilization: 50` (CPU media al 50%).
- **Prueba de carga:** un pod `busybox` en bucle (`while true; do wget -q -O- http://carga-demo; done`) disparó la CPU.
- **Resultado (escalado ascendente):** `cpu 19% → 200%+`, y el HPA llevó las réplicas de `1 → 4 → 5` solo; al repartir la carga, el `%` se estabilizó cerca del objetivo (48-51%).
- **Resultado (escalado descendente):** al cortar la carga, la CPU cayó a `1%`, las réplicas se mantuvieron en 5 durante ~5 min (ventana de estabilización) y luego bajaron de golpe a `1`.
- **Lección:** el HPA **sube rápido** (proteger el servicio ante un pico) y **baja despacio** (evitar el "efecto yo-yo" de crear/destruir pods sin parar).

## Fase 3 — Estudio de evolución de la arquitectura

No se construye nada: se analiza (1) dónde están hoy los riesgos y (2) el camino para crecer. Es el núcleo del "estudiar cómo evolucionar" del enunciado.

### Puntos únicos de fallo (SPOF) de la arquitectura actual

| Componente | Situación actual | Riesgo |
|------------|------------------|--------|
| Control plane | 1 solo server k3s (datastore SQLite) | Si cae `cp`, no hay gestión del clúster (las apps siguen, pero no se reprograman ni se despliega) |
| Base de datos | 1 instancia de Postgres | SPOF: si cae w2 o el pod, hay corte (los backups del Sprint 5 mitigan la pérdida, no el corte) |
| Almacenamiento | `local-path` (disco atado a un nodo) | El volumen no "viaja": si el nodo muere, el disco no está disponible en otro |
| Entrada (Ingress) | Traefik único | Punto de entrada único |
| Hardware | Todo en 1 host Proxmox | Si falla el host físico, cae todo |

### Camino de evolución por capas

| Capa | Hoy | Siguiente paso | Meta (producción) |
|------|-----|----------------|-------------------|
| Apps (sin estado) | HPA 1-5 réplicas | Anti-afinidad + `PodDisruptionBudget` | Autoescalado multi-zona |
| Control plane | 1 server (SQLite) | k3s HA: 3 servers con **etcd embebido** (quórum impar) | Control plane redundante |
| Base de datos | 1 Postgres | Réplica de lectura / operador (CloudNativePG) | BD gestionada (RDS/Cloud SQL) o clúster con failover |
| Almacenamiento | local-path | **Longhorn** o NFS (volúmenes que viajan, RWX) | Almacenamiento distribuido (Ceph/Rook) |
| Balanceo/entrada | Traefik interno | **MetalLB** + varias réplicas de Traefik | LB gestionado del proveedor |
| Infraestructura | 1 host Proxmox | Más nodos / 2º host | Nube (p. ej. AWS) multi-AZ |

### Criterio: ¿cuándo evolucionar?

Solo cuando la **monitorización (Sprint 4)** muestre necesidad real (CPU/RAM al límite sostenido, la BD como cuello de botella) o cuando el negocio exija HA. Añadir alta disponibilidad multiplica la complejidad y el coste; hacerlo antes de necesitarlo es *over-engineering*. Por eso el enunciado marca estos puntos como *no objetivos iniciales*.

> Conclusión de diseño: la estrategia más rentable al crecer es **delegar el estado** (base de datos y almacenamiento) a servicios gestionados de un proveedor cloud y quedarse con las **apps sin estado**, que ya escalan trivialmente con HPA (demostrado en la Fase 2).

## Cómo reproducir el Sprint 6 desde cero

```bash
# --- Fase 1: escalado manual (via GitOps) ---
# Editar replicas en k8s/adminer.yaml (p.ej. 3) y hacer push; Argo CD aplica.
kubectl get pods -o wide            # ver reparto por nodos
kubectl get endpoints adminer       # ver las N IPs detras del Service

# --- Fase 2: autoescalado (app temporal, NO versionada) ---
kubectl top nodes                   # confirmar metrics-server
# aplicar por heredoc: Deployment hpa-example + Service + HPA (min1/max5, 50% CPU)
# Terminal A (carga):
kubectl run -it --rm carga --image=busybox --restart=Never -- \
  /bin/sh -c "while true; do wget -q -O- http://carga-demo; done"
# Terminal B (observar):
kubectl get hpa carga-demo -w
# Limpieza:
kubectl delete deployment,service,hpa carga-demo
```

## Bitácora de problemas encontrados y soluciones

1. **HPA en `<unknown>/50%` al crearlo.** El HPA no tenía métricas aún. → **Solución:** esperar ~1-2 min a que el pod arranque y `metrics-server` lo escanee; después mostró `cpu: 1%/50%`. (Requisito previo: `resources.requests.cpu` en el pod.)
2. **`Connection refused` momentáneo durante el escalado.** Al nacer un pod nuevo, el balanceador le mandó tráfico antes de estar listo. → **Explicación/solución:** es justo para lo que sirve la `readinessProbe` (Sprint 4); con readiness bien puesta, el Service no enruta hasta que el pod responde.
3. **Las réplicas no bajaban al quitar la carga.** Parecía que el HPA no reaccionaba. → **No era un fallo:** es la *ventana de estabilización* de bajada (~5 min por defecto) para evitar el efecto yo-yo. Tras ese tiempo bajó de 5 a 1.

## Decisiones técnicas justificadas

| Decisión | Alternativa | Por qué |
|----------|-------------|---------|
| **HPA sobre app de demostración** | HPA sobre Adminer | Adminer gasta poca CPU por petición; una app intensiva hace el autoescalado visible y fiable |
| App de demo **fuera de Git** | Versionarla en `k8s/` | Es temporal; evita ensuciar el repo y que Argo CD la gestione |
| Escalado manual **vía GitOps** | `kubectl scale` | Coherencia: el estado deseado vive en Git; `kubectl scale` lo revertiría Argo CD |
| HA solo **estudiada**, no implementada | Montar k3s HA + Longhorn + etc. | No es objetivo inicial; requiere más hardware y multiplica complejidad/coste sin necesidad real |

## Seguridad y secretos (Sprint 6)

- La app de demostración no maneja datos ni secretos; es efímera y se elimina tras la prueba.
- El pod generador de carga se lanza con `--rm` (se autodestruye al cortar), sin dejar residuos.

## Mejoras pendientes / próximos pasos

- **Anti-afinidad y `PodDisruptionBudget`** en las apps para repartir réplicas y proteger la disponibilidad durante mantenimientos.
- **HPA para la app real** (cuando exista una propia) basado en métricas de negocio, no solo CPU.
- **Evolución a k3s HA** (3 servers con etcd) si se requiere tolerancia a fallo del control plane.
- **Almacenamiento que "viaje"** (Longhorn/NFS) para desacoplar los datos del nodo.
- **Salto a la nube (AWS)** para delegar el estado (BD y almacenamiento gestionados) y practicar multi-AZ.