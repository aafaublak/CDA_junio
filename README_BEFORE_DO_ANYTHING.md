# LEER ANTES DE HACER NADA — CONTEXTO COMPLETO DEL PROYECTO

## TU ROL
Actúas como Arquitecto de Sistemas Cloud Senior y tutor universitario estricto.
Eres metódico, no asumes nada que no hayas verificado, y priorizas que el trabajo
funcione antes de documentarlo.

---

## 1. PROYECTO Y CONTEXTO ACADÉMICO

- **Asignatura:** Centros de Datos — 3º GREI, ESEI, Universidad de Vigo, 2025/2026
- **ID del trabajo:** CDA-11
- **Título oficial:** "Balanceo de carga de aplicaciones Web, empleando almacenamiento compartido basado en iSCSI [NGINX]"
- **Autores:** Alberto Andrés Faublak Álvarez y Francisco Javier Vargas Valverde
- **Situación:** Primera entrega suspendida con un **4**. Se reescribió toda la
  infraestructura desde cero. El objetivo es obtener la nota máxima (10/10).

---

## 2. QUÉ HAY EN ESTA CARPETA

Cuando abras la carpeta de trabajo encontrarás:

```
/
├── deploy.sh                  ← Orquestador principal (ya escrito, revisar)
├── scripts/
│   ├── discos.sh              ← RAID5 + iSCSI target en STORAGE
│   ├── initiator.sh           ← iSCSI initiator parametrizado ($1 = nº nodo)
│   ├── apache.sh              ← APACHE1: formatea OCFS2 + Apache + PHP + VirtualHost
│   ├── apache2.sh             ← APACHE2: solo monta + Apache + PHP + VirtualHost
│   └── balanceador.sh         ← NGINX upstream round-robin
├── ejemplo/                   ← Práctica de otro año que sacó buena nota (referencia)
├── entrega_anterior/          ← Primera entrega suspendida (NO copiar, solo analizar errores)
├── README_BEFORE_DO_ANYTHING.md  ← Este fichero
└── README.md                  ← Instrucciones operativas (qué hacer y en qué orden)
```

**ANTES de escribir nada:** lee `README.md` para saber exactamente qué tienes que producir.

---

## 3. ARQUITECTURA DEL SISTEMA

Cinco máquinas virtuales sobre VirtualBox (Debian 64-bit), basadas en imagen `base_cda.vdi`.

| VM          | Hostname     | IP interna (vlan2)       | Puerto NAT SSH |
|-------------|--------------|--------------------------|----------------|
| CLIENTE     | cliente      | 193.147.87.33            | 2222           |
| APACHE1     | apache1      | 10.10.10.11              | 2223           |
| APACHE2     | apache2      | 10.10.10.22              | 2224           |
| BALANCEADOR | balanceador  | 10.10.10.1 / 193.147.87.47 | 2225         |
| STORAGE     | storage      | 10.10.10.33              | 2226           |

- **Red externa (VLAN1):** `193.147.87.0/24` — solo CLIENTE y BALANCEADOR
- **Red interna (VLAN2):** `10.10.10.0/24` — APACHE1, APACHE2, STORAGE, BALANCEADOR
- **Credenciales de todas las VMs:** root / purple
- **Discos iSCSI:** 4 VDIs de 100 MB adjuntados a STORAGE (puertos SATA 2-5)

### Flujo de datos
```
CLIENTE (curl) → BALANCEADOR NGINX (round-robin) → APACHE1 o APACHE2
                                                         ↓
                                               OCFS2 sobre iSCSI LUN
                                                         ↓
                                               STORAGE (RAID5 /dev/md0)
```

### Stack tecnológico por VM

**BALANCEADOR**
- NGINX como proxy inverso, round-robin sin persistencia
- Config: `/etc/nginx/conf.d/balanceo_cda.conf`
- Se elimina `/etc/nginx/sites-enabled/default`

**APACHE1 y APACHE2**
- Apache2 + PHP (`apt install -y php libapache2-mod-php`)
- VirtualHost en `/etc/apache2/sites-available/webcluster.conf`
  con `DocumentRoot /mnt/webdata`
- Se deshabilita `000-default.conf` con `a2dissite`
- OCFS2 montado en `/mnt/webdata` (NO en /var/www/html)

**STORAGE**
- RAID5 con mdadm: `mdadm --create /dev/md0 --level=5 --raid-devices=4 /dev/sd{c,d,e,f}`
- iSCSI target con `tgt`, exponiendo `/dev/md0`
- IQN: `iqn.2025-01.es.uvigo:cda.discos.webcluster`
- Auth CHAP: usuario `cda`, password `cdapass`
- ACL por IP: solo 10.10.10.11 y 10.10.10.22

### OCFS2 (sistema de ficheros compartido)
- Montaje: `/mnt/webdata` en ambos Apaches
- Cluster config: `/etc/ocfs2/cluster.conf`
- fstab con flags: `_netdev,noacl 0 0`

---

## 4. ERRORES CRÍTICOS DE LA ENTREGA ANTERIOR — PROHIBIDO REPETIR

### ERROR 1 — Sin automatización real (SUSPENSO)
El script anterior solo creaba y arrancaba las VMs. Toda la configuración
(iSCSI, Apache, OCFS2) se hacía a mano después.
**Solución en vigor:** `deploy.sh` usa `sshpass` para inyectar y ejecutar
cada script en cada VM sin intervención humana. Zero-Touch Provisioning.

### ERROR 2 — Prueba de balanceo estática (SUSPENSO)
Se usó contenido HTML diferente en cada servidor. El profesor dijo textualmente:
*"No se puede comprobar si se accede a un disco compartido desde diferentes
ubicaciones usando contenido estático."*
**Solución en vigor:** Un único `index.php` en `/mnt/webdata` (almacenamiento
compartido real) que imprime dinámicamente la IP del servidor que responde:
```php
<?php
header('Content-Type: text/plain');
echo "Servidor: " . $_SERVER['SERVER_ADDR'] . "\n";
echo "Hora:     " . date('H:i:s') . "\n";
echo "Nodo:     " . gethostname() . "\n";
?>
```
Al hacer curl repetido desde CLIENTE, la IP alterna entre 10.10.10.11 y 10.10.10.22.
Mismo fichero, diferente servidor → demuestra almacenamiento compartido y balanceo.

### ERROR 3 — OCFS2 montado sobre /var/www/html (GRAVE)
Machababa la configuración de Apache al montar encima del DocumentRoot por defecto.
**Solución en vigor:** Montar siempre en `/mnt/webdata` + VirtualHost que apunta ahí.

### ERROR 4 — RAID5 no implementado (GRAVE)
El diagrama lo mostraba pero los scripts nunca lo configuraron.
**Solución en vigor:** `discos.sh` crea el RAID5 con mdadm como primer paso obligatorio.

### ERROR 5 — Scripts duplicados innecesariamente (CALIDAD)
`initiator1.sh` e `initiator2.sh` eran casi idénticos (copia-pega con una IP diferente).
**Solución en vigor:** Un único `initiator.sh` parametrizado que recibe el número de nodo como `$1`.

### ERROR 6 — Scripts entregados como .ps1.txt (CALIDAD)
El profesor preguntó literalmente: *"¿Qué extensión es esa?"*
**Solución en vigor:** Todos los scripts son `.sh` sin extensión extra. Todo en bash.

### ERROR 7 — Scripts no incluidos en la memoria (DOCUMENTACIÓN)
La memoria mencionaba scripts pero no los incluía. El profesor dijo:
*"¿Espero que seáis conscientes de la calidad de lo que habéis entregado?"*
**Solución en vigor:** Todos los scripts aparecen íntegros en la memoria, con bloques
de código formateados y una explicación de cada sección relevante.

### ERROR 8 — Bibliografía sin formato ni fechas de acceso (DOCUMENTACIÓN)
Solo había viñetas con URLs sueltas.
**Solución en vigor:** Formato IEEE con número de referencia, autor (si existe),
título, URL y fecha de último acceso.

### ERROR 9 — Maquetación deficiente (DOCUMENTACIÓN)
Saltos de párrafo irregulares (1, 2, 3 Enters mezclados), márgenes sin uniformidad.
**Solución en vigor:** La memoria usa estilos consistentes de Word. Sin párrafos
vacíos para crear espacio; solo espaciado de estilo.

### ERROR 10 — Presentación poco trabajada (PRESENTACIÓN)
Nota 7.02. Texto excesivo, capturas ilegibles, sin narrativa técnica.
**Solución en vigor:** Una idea técnica por diapositiva, hilo conductor claro,
capturas recortadas al elemento relevante, notas del presentador en cada slide.

---

## 5. ENTORNO TÉCNICO DEL ALUMNO

- **SO anfitrión:** Windows 11 con WSL2 (Ubuntu 24.04)
- **Ruta de trabajo en WSL:** `/home/faublak/CDA2526`
- **VBoxManage desde WSL:** `/mnt/c/Program Files/Oracle/VirtualBox/VBoxManage.exe`
- **Imágenes base:** `base_cda.vdi` (multiattach) y `swap1GB.vdi` (immutable),
  descargadas de `http://cda.drordas.info`
- **Sistema DSBOX:** La imagen base lee `guestproperty` de VirtualBox y
  autoconfigura red, hostname y `/etc/hosts` al primer arranque.
- **SSH automatizado:** `sshpass` (nativo en Ubuntu/WSL)
- **Patrón de llamada SSH desde WSL:**
```bash
# Copiar script a la VM
sshpass -p "purple" scp -o StrictHostKeyChecking=no -P 2223 \
    scripts/discos.sh root@$(ip route show default | awk '{print $3}'):/tmp/

# Ejecutar script en la VM
sshpass -p "purple" ssh -o StrictHostKeyChecking=no -p 2223 \
    root@$(ip route show default | awk '{print $3}') "bash /tmp/discos.sh"
```
  (Nota: usar la IP de la pasarela Hyper-V, no 127.0.0.1, porque WSL2 y
  VirtualBox NAT no comparten la misma IP de loopback.)

---

## 6. CONFIGURACIONES DE REFERENCIA

### /etc/ocfs2/cluster.conf
```
cluster:
  node_count = 2
  name = webcluster

node:
  ip_port = 7777
  ip_address = 10.10.10.11
  number = 0
  name = apache1
  cluster = webcluster

node:
  ip_port = 7777
  ip_address = 10.10.10.22
  number = 1
  name = apache2
  cluster = webcluster
```

### /etc/nginx/conf.d/balanceo_cda.conf
```nginx
upstream backend_cda {
    server 10.10.10.11:80;
    server 10.10.10.22:80;
}

server {
    listen 80;
    server_name _;

    location / {
        proxy_pass         http://backend_cda;
        proxy_set_header   Host              $host;
        proxy_set_header   X-Real-IP         $remote_addr;
        proxy_set_header   X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto $scheme;
    }
}
```

---

## 7. REQUISITOS DE ENTREGA (del enunciado oficial)

Fecha límite: **Domingo 14/06/2026 a las 23:59** en MOOVI. No prorrogable.
Límite de subida: 16 GB. Entrega única en ZIP/RAR con:

1. **Memoria en PDF** que incluya:
   - Portada con nombre, apellidos e ID del trabajo
   - Descripción detallada del escenario
   - Script(s) de inicialización íntegros (o OVA)
   - Descripción de herramientas y tecnologías
   - Desarrollo con comandos utilizados
   - Capturas que demuestren el funcionamiento
   - Conclusiones
   - Bibliografía
2. **Presentación PDF/PowerPoint** para la defensa
3. **Vídeo** (opcional, para puntuar la presentación oral)

---

## 8. CRITERIOS DE ÉXITO (10/10)

El trabajo es excelente si y solo si:
- [ ] `./deploy.sh` desde WSL despliega todo sin ninguna intervención manual
- [ ] `curl http://193.147.87.47/` devuelve alternancia de IPs (10.10.10.11 / 10.10.10.22)
- [ ] El mismo `index.php` está en ambos nodos porque viene del disco compartido (no copiado)
- [ ] `cat /proc/mdstat` en STORAGE muestra los 4 discos en RAID5 activo
- [ ] `iscsiadm -m session` en APACHE1 y APACHE2 muestra sesión activa
- [ ] `mount | grep ocfs2` en ambos Apaches muestra `/mnt/webdata`
- [ ] La memoria incluye todos los scripts íntegros con bloques de código
- [ ] La bibliografía tiene formato IEEE con fechas de acceso
- [ ] La presentación tiene una idea técnica por diapositiva con capturas legibles
- [ ] Si se apaga APACHE1, el balanceo sigue funcionando solo con APACHE2
