# Arquitectura de Mini Cloud: entorno de staging

> Documento de **diseño inicial**. Lo que se construyó finalmente, con los problemas y sus soluciones, está en [docs/documentation.md](docs/documentation.md).

## 1. Objetivo y alcance

Definir cómo será el entorno de **staging** (pruebas) de Mini Cloud antes de
implementarlo. El entorno es una pequeña plataforma que ejecuta una aplicación
web de ejemplo sobre un cluster de Kubernetes ligero (k3s), construido con
máquinas virtuales en un equipo propio.

La aplicación es deliberadamente sencilla (una página de prueba). Su único
propósito es comprobar que la plataforma puede ejecutar y exponer una web. Se
podrá sustituir por otra más adelante sin modificar la plataforma.

**Fuera del alcance de esta primera fase:** alta disponibilidad real, dominio público,
CI/CD, monitorización, backups automáticos y producción. Se abordarán en
sprints posteriores.

## 2. Componentes y cómo se comunican

| Componente | Qué hace | Se comunica con |
|---|---|---|
| Control plane (k3s server) | Decide qué se ejecuta y dónde | Workers |
| Workers (k3s agent) | Ejecutan los contenedores | Control plane |
| Ingress (Traefik, incluido en k3s) | Recibe el tráfico web, redirige HTTP a HTTPS y lo reparte | Aplicación |
| Aplicación | Sirve la web de prueba | Base de datos |
| Base de datos | Guarda los datos | Solo la aplicación |
| Almacenamiento persistente | Conserva los datos de la base de datos | Base de datos |

**Recorrido de una petición:** usuario → Ingress (443) → aplicación → base de
datos → respuesta.

## 3. Recursos de infraestructura

| Recurso | Cantidad | Detalle |
|---|---|---|
| Máquinas virtuales | 3 | 1 control plane + 2 workers |
| vCPU por VM | 2 | |
| RAM por VM | 6 GB | Total 18 GB (el diseño inicial preveía 2 GB por VM) |
| Disco por VM | 40 GB | El diseño inicial preveía 20 GB |
| Sistema operativo | Ubuntu Server LTS | Versión concreta a fijar al implementar |
| Red | 1 red privada entre VMs | Las VMs se hablan sin exponerse al exterior |
| Herramienta de virtualización | Proxmox | |
| Distribución de Kubernetes | k3s | |

## 4. Acceso al entorno

- Administración solo mediante SSH con clave (sin contraseña).
- Cada persona del equipo tiene su propio usuario y su propio par de claves
  SSH (la privada se queda con ella; solo se instala en las VMs la pública).
- Solo los usuarios que lo necesiten tendrán permisos de administrador (`sudo`).
- Dar o quitar acceso a alguien se hace desde el repositorio (lista de usuarios
  y claves públicas); se automatizará más adelante.
- El acceso al API de Kubernetes (`kubectl`) se limita a quien administre el cluster.


## 5. Seguridad y exposición de servicios

### Puertos

| Puerto | Para qué sirve | ¿Accesible? |
|---|---|---|
| 443 | Web por HTTPS | Sí (Ingress) |
| 80 | Solo redirigir a HTTPS | Sí (Ingress) |
| 22 | Administración por SSH | Sí, solo con clave y desde la red permitida |
| 6443 | API de Kubernetes | Solo administradores y nodos del cluster |
| Base de datos | Guardar datos | No; solo accesible desde la aplicación |

### Requisitos mínimos de seguridad

1. Login SSH por contraseña desactivado y login directo como root desactivado.
2. Un usuario por persona, con `sudo` solo para quien lo necesite.
3. Firewall activo en cada VM: todo cerrado salvo lo indicado en la tabla.
4. La base de datos no publica ningún puerto hacia fuera del cluster.
5. Los secretos (contraseñas, claves, tokens) **nunca** se guardan en el
   repositorio. El `.gitignore` excluye `.env`, claves y archivos de estado.
6. Actualizaciones de seguridad automáticas en las VMs.
7. Ninguna imagen de contenedor con credenciales incluidas.

### Trazabilidad

- Las decisiones de diseño se registran en Git (autor, fecha y motivo en cada
  commit o Pull Request).
- Los accesos al servidor y el uso de `sudo` quedan en los logs del sistema.
- Cada persona tiene usuario propio, para saber quién hizo cada acción.

### Limitaciones asumidas

- Las VMs están en una red local, no en Internet. El dominio público y el HTTPS
  con certificado real (Sprint 2) requerirán una solución adicional (por ejemplo,
  un túnel). Mientras tanto, HTTPS usará un certificado autofirmado.
- El rendimiento depende del equipo anfitrión, que es también un punto único de fallo.

## 6. Decisiones y alternativas

### D1: Entorno de ejecución
- **Opciones:** (A) servidores en un proveedor cloud (Hetzner), (B) máquinas virtuales en un equipo propio.
- **Decisión:** B.
- **Motivo:** la idea inicial era usar Hetzner, pero mantener varios servidores encendidos tenía un coste mensual alto para un proyecto de aprendizaje. Con un laboratorio en casa sobre Proxmox se puede practicar con varios nodos sin esa cuota.
- **Consecuencias:** sin exposición real a Internet; HTTPS y dominio requerirán una solución adicional; el rendimiento depende del equipo.

### D2: Número de nodos
- **Opciones:** (A) una sola máquina, (B) tres máquinas.
- **Decisión:** B.
- **Motivo:** el objetivo declarado es practicar Kubernetes, que necesita varios nodos para que tenga sentido planificar, repartir y tolerar fallos.
- **Consecuencias:** mayor consumo de recursos y complejidad; el equipo anfitrión sigue siendo un único punto de fallo.

### D3: Distribución de Kubernetes
- **Opciones:** (A) k3s, (B) Kubernetes completo con kubeadm.
- **Decisión:** A.
- **Motivo:** más ligero y fácil de instalar; incluye Ingress (Traefik) y almacenamiento local de serie.
- **Consecuencias:** algunas decisiones vienen preconfiguradas; se podrá migrar a kubeadm si hiciera falta.

### D4: Sistema operativo
- **Opciones:** (A) Ubuntu LTS, (B) Debian.
- **Decisión:** A.
- **Motivo:** gran cantidad de documentación, curva de aprendizaje suave y soporte de seguridad de larga duración.
- **Consecuencias:** incluye algo más de software preinstalado que Debian.

### D5: Acceso
- **Opciones:** (A) SSH con clave y usuario por persona, (B) SSH con contraseña, (C) usuario compartido.
- **Decisión:** A.
- **Motivo:** más seguro frente a intentos de adivinar contraseñas, permite quitar accesos individualmente y mantiene trazabilidad.
- **Consecuencias:** hay que gestionar las claves públicas del equipo.

### D6: Puerto 80
- **Opciones:** (A) abierto solo para redirigir a HTTPS, (B) cerrado.
- **Decisión:** A.
- **Motivo:** evita errores a quien entre por `http://` y facilitará la obtención de certificados reales más adelante.
- **Consecuencias:** una pequeña superficie expuesta adicional; en el 80 no se sirve contenido, solo la redirección.

### D7: Aplicación de prueba
- **Opciones:** (A) aplicación mínima de ejemplo, (B) aplicación real desde el inicio.
- **Decisión:** A.
- **Motivo:** el objetivo es la plataforma, no la aplicación; la real llega en el Sprint 2.
- **Consecuencias:** hay que sustituirla más adelante, lo que no debe afectar a la plataforma.

### D8: Herramienta de virtualización
- **Opciones:** (A) Vagrant + VirtualBox, (B) Multipass, (C) KVM/libvirt, (D) Proxmox.
- **Decisión:** D.
- **Motivo:** (D) ofrece una solución más completa y profesional para la gestión de máquinas virtuales.
- **Consecuencias:** requiere un sistema operativo compatible y conocimientos adicionales para su configuración.

### D9: Gestión de secretos
- **Opciones:** (A) fuera del repositorio mediante variables de entorno y archivos ignorados por Git, (B) en el repositorio cifrados.
- **Decisión:** A.
- **Motivo:** más simple y suficiente para esta fase.
- **Consecuencias:** cada persona debe obtener los secretos por un canal seguro; se podrá estudiar el cifrado más adelante.

### D10: HTTPS en staging
- **Opciones:** (A) certificado autofirmado, (B) certificado real mediante dominio y túnel.
- **Decisión:** A.
- **Motivo:** no hay exposición pública, así que no se puede validar un certificado real todavía.
- **Consecuencias:** los navegadores mostrarán un aviso; se revisará en el Sprint 2.