# GUIÓN DE PRUEBAS — CDA-11

> **Proyecto:** Balanceo de carga de aplicaciones Web con almacenamiento compartido iSCSI [NGINX]
> **Asignatura:** Centros de Datos — 3º GREI, ESEI, Universidad de Vigo, 2025/26
> **Autores:** Alberto Andrés Faublak Álvarez · Francisco Javier Vargas Valverde
> **ID del trabajo:** CDA-11

Este guion contiene los comandos exactos a ejecutar y la salida esperada para
demostrar que el clúster está operativo. Todas las pruebas se lanzan desde el
host WSL2 (Ubuntu 24.04) sobre Windows 11 con VirtualBox 7.

Antes de empezar, exportar la pasarela Hyper-V que usa el NAT de VirtualBox:

```bash
export GW=$(ip route show default | awk '{print $3}')
echo "Pasarela: $GW"
```

Las contraseñas de todas las VMs son **root / purple** y los puertos NAT son:
`CLIENTE=2222`, `APACHE1=2223`, `APACHE2=2224`, `BALANCEADOR=2225`, `STORAGE=2226`.

---

## 2.1 Verificación del RAID5 en STORAGE

Comprueba que `mdadm` ha creado un array RAID5 activo con 4 discos.

```bash
sshpass -p "purple" ssh -p 2226 root@$GW "cat /proc/mdstat"
```

**Salida esperada (resumida):**

```
Personalities : [raid6] [raid5] [raid4]
md0 : active raid5 sdf[3] sde[2] sdd[1] sdc[0]
      300288 blocks super 1.2 level 5, 512k chunk, algorithm 2 [4/4] [UUUU]
```

Lo importante: `active raid5`, 4 discos `[UUUU]` (todos Up), `0 failed`.

Verificación complementaria del estado detallado:

```bash
sshpass -p "purple" ssh -p 2226 root@$GW "mdadm --detail /dev/md0 | head -20"
```

---

## 2.2 Verificación de la sesión iSCSI en APACHE1 y APACHE2

Comprueba que ambos Apaches tienen sesión iSCSI activa contra el target del
STORAGE.

```bash
sshpass -p "purple" ssh -p 2223 root@$GW "iscsiadm -m session"
sshpass -p "purple" ssh -p 2224 root@$GW "iscsiadm -m session"
```

**Salida esperada (en cada nodo):**

```
tcp: [1] 10.10.10.33:3260,1 iqn.2025-01.es.uvigo:cda.discos.webcluster (non-flash)
```

Lo importante: una sesión TCP a `10.10.10.33:3260` con el IQN del target.

---

## 2.3 Verificación de OCFS2 montado en ambos Apaches

Comprueba que `/mnt/webdata` está montado como OCFS2 en los dos nodos.

```bash
sshpass -p "purple" ssh -p 2223 root@$GW "mount | grep ocfs2"
sshpass -p "purple" ssh -p 2224 root@$GW "mount | grep ocfs2"
```

**Salida esperada (en cada nodo):**

```
/dev/sdc on /mnt/webdata type ocfs2 (rw,_netdev,...)
```

(El nombre del disco — `/dev/sdc`, `/dev/sdb`, etc. — depende de la enumeración
del kernel; lo importante es el tipo `ocfs2` y el punto de montaje
`/mnt/webdata`.)

---

## 2.4 Prueba de fichero compartido real

Demuestra que `/mnt/webdata` es un único FS compartido: lo que se escribe en
APACHE1 es inmediatamente visible en APACHE2 (y viceversa).

```bash
# Crear fichero desde APACHE1
sshpass -p "purple" ssh -p 2223 root@$GW \
    "echo 'prueba_compartida_OCFS2' > /mnt/webdata/test_compartido.txt"

# Leer fichero desde APACHE2
sshpass -p "purple" ssh -p 2224 root@$GW \
    "cat /mnt/webdata/test_compartido.txt"
```

**Salida esperada:**

```
prueba_compartida_OCFS2
```

Limpieza opcional:

```bash
sshpass -p "purple" ssh -p 2223 root@$GW "rm /mnt/webdata/test_compartido.txt"
```

---

## 2.5 Prueba de balanceo dinámico (LA PRUEBA PRINCIPAL)

Ésta es la prueba que el profesor declaró imprescindible: con un único fichero
PHP en el almacenamiento compartido, las peticiones consecutivas deben
devolver IPs alternantes (10.10.10.11 / 10.10.10.22), demostrando a la vez
balanceo y disco compartido.

```bash
sshpass -p "purple" ssh -p 2222 root@$GW \
    "for i in \$(seq 1 6); do curl -s http://193.147.87.47/; echo '---'; done"
```

**Salida esperada (alternancia entre los dos servidores):**

```
========================================
   CLUSTER WEB - PRUEBA DE BALANCEO
========================================
Servidor (IP):   10.10.10.11
Nodo (hostname): apache1
Hora actual:     2026-05-05 12:00:00
========================================
Almacenamiento: iSCSI + OCFS2 (RAID5)
Balanceador:    NGINX Round-Robin
========================================
---
========================================
   CLUSTER WEB - PRUEBA DE BALANCEO
========================================
Servidor (IP):   10.10.10.22
Nodo (hostname): apache2
Hora actual:     2026-05-05 12:00:00
========================================
Almacenamiento: iSCSI + OCFS2 (RAID5)
Balanceador:    NGINX Round-Robin
========================================
---
... (alternancia continúa para las 6 peticiones)
```

Por qué esta prueba es decisiva:

- El **mismo `index.php`** vive en `/mnt/webdata` (disco compartido OCFS2/iSCSI):
  no son copias locales en cada Apache.
- Cuando responde APACHE1 imprime su IP `10.10.10.11`; cuando responde APACHE2
  imprime `10.10.10.22`. La alternancia perfecta prueba el round-robin.
- Si falsificásemos el contenido en cada nodo, no sería válido: por eso el
  trabajo anterior fue suspendido.

---

## 2.6 Prueba de tolerancia a fallos

Apaga APACHE1 y comprueba que el servicio sigue respondiendo (solo desde
APACHE2). NGINX detecta el fallo del upstream y enruta todas las peticiones al
nodo sano.

```bash
# Apagar APACHE1 desde el host (WSL → VBoxManage)
"/mnt/c/Program Files/Oracle/VirtualBox/VBoxManage.exe" controlvm APACHE1_cda poweroff

# Esperar unos segundos a que NGINX marque el upstream como down
sleep 5

# Lanzar 4 peticiones — todas deberían contestarse desde 10.10.10.22
sshpass -p "purple" ssh -p 2222 root@$GW \
    "for i in \$(seq 1 4); do curl -s http://193.147.87.47/; echo '---'; done"
```

**Salida esperada:** las 4 respuestas con `Servidor (IP): 10.10.10.22`.

Para volver al estado inicial:

```bash
"/mnt/c/Program Files/Oracle/VirtualBox/VBoxManage.exe" startvm APACHE1_cda --type headless
```

---

## 2.7 Validación end-to-end desde PowerShell + monitor.php

Esta es la prueba global que demuestra que **todo el sistema funciona en
conjunto**, lanzada exactamente como lo haría un usuario final desde Windows:
PowerShell abre WSL, ejecuta `deploy.sh`, el script monta un túnel SSH y abre
el navegador sobre `monitor.php`, donde se ve en directo el balanceo y el
acceso al disco compartido.

### Paso 1 — Lanzar el despliegue desde PowerShell (Windows 11)

Abrir **PowerShell** y ejecutar:

```powershell
# Lanzar deploy.sh dentro de WSL (Ubuntu 24.04)
wsl -d Ubuntu-24.04 -- bash -lc "cd ~/CDA2526 && chmod +x deploy.sh && ./deploy.sh"
```

> Si la distro WSL tiene otro nombre, sustitúyelo o usa simplemente `wsl --` para
> la distro por defecto. En modo verboso, anteponer `DEBUG=1`.

Lo que ocurre paso a paso:

1. PowerShell delega la ejecución en WSL.
2. `deploy.sh` crea/arranca las 5 VMs y les inyecta los scripts vía SSH.
3. Al final, abre **VirtualBox Manager** (5 VMs en *Running*) y monta un
   **túnel SSH** `localhost:8080 → BALANCEADOR:80`.
4. Lanza el navegador predeterminado en
   `http://localhost:8080/monitor.php`.

### Paso 2 — Verificar el balanceo en directo con monitor.php

`monitor.php` es un panel HTML+JS alojado en `/mnt/webdata/monitor.php`
(es decir, en el **disco compartido OCFS2**). Al abrirlo:

- Cada **2 segundos** (intervalo configurable) hace `fetch()` a
  `monitor.php?api=1`. NGINX reparte cada llamada por Round-Robin entre
  APACHE1 y APACHE2.
- La respuesta JSON contiene la IP del servidor que ha contestado
  (`$_SERVER['SERVER_ADDR']`) y su hostname.
- El panel actualiza dos tarjetas (apache1 / apache2), una barra de
  distribución porcentual y un *log en vivo* con cada respuesta.

**Qué hay que ver para considerar la prueba superada:**

| Indicador del panel                              | Resultado correcto                                     |
|--------------------------------------------------|--------------------------------------------------------|
| Tarjeta de **APACHE1 (10.10.10.11)**              | Su contador sube cada 2 ciclos (~50 % del tráfico)     |
| Tarjeta de **APACHE2 (10.10.10.22)**              | Su contador sube cada 2 ciclos (~50 % del tráfico)     |
| Barra de distribución                            | Se estabiliza cerca de 50 / 50                          |
| Log en vivo                                      | Alterna líneas con IP `…11` y `…22`                    |
| Latencia mostrada                                | < 50 ms (red interna VirtualBox)                       |

> **Por qué esto demuestra a la vez balanceo y storage compartido:** el fichero
> `monitor.php` físicamente sólo existe **una vez**, en el LUN OCFS2.
> Si los dos Apaches lo sirven con respuestas válidas y alternantes, eso prueba
> que ambos están leyendo el mismo fichero del disco común (iSCSI + OCFS2 +
> RAID5) **y** que NGINX está repartiendo correctamente las peticiones.

### Paso 3 — Verificar el almacenamiento desde el propio monitor

Sin salir del navegador, abrir una segunda pestaña con
`http://localhost:8080/index.php` y refrescar varias veces (F5). El campo
`Servidor (IP)` debe alternar entre `10.10.10.11` y `10.10.10.22` con la
misma hora del sistema (porque `date()` se calcula en cada nodo, pero el
PHP que se ejecuta es exactamente el mismo). Esta es la prueba clave del
trabajo, ahora hecha desde una interfaz gráfica.

### Paso 4 — Inyectar contenido desde APACHE1, verlo desde APACHE2

Para confirmar que la prueba no está falseada (es decir, que el FS realmente
es compartido y no son copias paralelas), volver a PowerShell y ejecutar:

```powershell
# Crear un fichero desde APACHE1 a través del túnel ya montado (puerto NAT 2223)
wsl -- bash -lc 'sshpass -p purple ssh -o StrictHostKeyChecking=no -p 2223 root@$(ip route show default | awk "{print \$3}") "echo PRUEBA_E2E_$(date +%s) > /mnt/webdata/e2e.txt"'

# Pedir esa misma URL al BALANCEADOR repetidas veces (round-robin)
wsl -- bash -lc 'sshpass -p purple ssh -o StrictHostKeyChecking=no -p 2222 root@$(ip route show default | awk "{print \$3}") "for i in 1 2 3 4; do curl -s http://193.147.87.47/e2e.txt; done"'
```

Las 4 líneas devueltas deben ser **idénticas** (mismo contenido escrito
una sola vez en APACHE1, leído por ambos nodos), independientemente de que
NGINX haya enrutado a APACHE1 o APACHE2.

### Paso 5 — Tolerancia a fallos en directo

Con el navegador abierto en `monitor.php`, apagar APACHE1 desde
PowerShell:

```powershell
& "C:\Program Files\Oracle\VirtualBox\VBoxManage.exe" controlvm APACHE1_cda poweroff
```

En el panel debe verse cómo:

1. Las primeras 1-2 peticiones que toquen APACHE1 marcan **timeout** (NGINX
   espera unos segundos antes de declararlo caído).
2. A partir de ahí, el contador de APACHE1 se estanca y todas las nuevas
   respuestas vienen de APACHE2 (10.10.10.22). La barra de distribución se
   inclina hacia el morado al 100 %.
3. El servicio web sigue respondiendo sin error 5xx para el usuario final.

Restaurar el estado:

```powershell
& "C:\Program Files\Oracle\VirtualBox\VBoxManage.exe" startvm APACHE1_cda --type headless
```

Tras unos minutos, el contador de APACHE1 vuelve a moverse y la
distribución se reequilibra.

---

## Resumen de verificación

| #   | Prueba                          | Validación clave                                           |
|-----|---------------------------------|------------------------------------------------------------|
| 2.1 | RAID5 en STORAGE                | `md0` activo, 4 discos `[UUUU]`                            |
| 2.2 | Sesión iSCSI                    | Sesión TCP a `10.10.10.33:3260` con el IQN correcto        |
| 2.3 | OCFS2 montado                   | `/mnt/webdata` tipo `ocfs2` en ambos Apaches               |
| 2.4 | Fichero compartido              | Escritura en APACHE1 visible en APACHE2                    |
| 2.5 | Balanceo dinámico               | 6 peticiones, IPs alternantes, mismo `index.php`           |
| 2.6 | Tolerancia a fallos             | Tras apagar APACHE1, todas las respuestas vienen de APACHE2|
| 2.7 | E2E desde PowerShell + monitor  | El panel reparte 50/50, alterna IPs, y al apagar APACHE1 sigue|

Si las 7 pruebas devuelven la salida esperada, el clúster cumple **todos los
criterios de éxito 10/10** definidos en `README_BEFORE_DO_ANYTHING.md` § 8.
