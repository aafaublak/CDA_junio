# README — INSTRUCCIONES OPERATIVAS PARA COWORK

> **Lee primero `README_BEFORE_DO_ANYTHING.md`** para tener el contexto completo
> del proyecto, la arquitectura y todos los errores del pasado que NO debes repetir.
> Este fichero es tu lista de tareas de ejecución.

---

## FASE 0 — ANÁLISIS PREVIO (hacer antes de escribir nada)

Antes de tocar ningún fichero, haz lo siguiente en orden:

1. **Lee `README_BEFORE_DO_ANYTHING.md` completo.** No asumas nada.

2. **Abre y lee `entrega_anterior/`** para entender exactamente qué falló.
   Identifica concretamente:
   - ¿Qué hacía el script? ¿Qué no hacía?
   - ¿Cómo era la prueba de balanceo? ¿Por qué no servía?
   - ¿Cómo era la memoria? ¿Qué le faltaba?

3. **Abre y lee `ejemplo/`** para entender el estándar esperado:
   - ¿Qué estructura tiene la memoria?
   - ¿Cómo están documentados los scripts?
   - ¿Cómo son las capturas y las pruebas?

4. **Lee los scripts existentes** (`deploy.sh` y `scripts/*.sh`):
   - Verifica que el flujo de dependencias es correcto (ver Sección 1 abajo)
   - Identifica cualquier bug, antipatrón o error crítico antes de documentar
   - **Si encuentras errores en los scripts, corrígelos antes de pasar a la Fase 1**

5. **Reporta** qué has encontrado en cada paso antes de continuar.

---

## FASE 1 — REVISIÓN Y CORRECCIÓN DE SCRIPTS

Revisa cada script contra la lista de requisitos. Corrígelo si es necesario.

### deploy.sh — Orquestador principal
Debe hacer exactamente esto, en este orden:
```
1. Calcular la IP de la pasarela Hyper-V: GW=$(ip route show default | awk '{print $3}')
2. Para cada VM: copiar el script correspondiente con scp a /tmp/ usando sshpass
3. Ejecutar el script remoto con ssh + sshpass
4. Respetar el árbol de dependencias (orden estricto):
     STORAGE → discos.sh
     APACHE1 → initiator.sh 1
     APACHE2 → initiator.sh 2
     APACHE1 → apache.sh
     APACHE2 → apache2.sh
     BALANCEADOR → balanceador.sh
5. Usar nc (netcat) para esperar a que el puerto 22 esté abierto antes de conectar
6. Verificación final: ejecutar 6 curl http://193.147.87.47/ desde CLIENTE
   y mostrar las IPs que responden
```

Checklist de calidad para deploy.sh:
- [ ] Usa `set -e` al inicio para abortar ante cualquier error
- [ ] Usa `$GW` (pasarela Hyper-V), nunca `127.0.0.1` ni `localhost`
- [ ] Los puertos NAT son: CLIENTE=2222, APACHE1=2223, APACHE2=2224, BALANCEADOR=2225, STORAGE=2226
- [ ] Tiene mensajes de progreso claros en cada paso (`echo ">>> [STORAGE] Configurando RAID5..."`)
- [ ] El bucle de espera SSH tiene timeout razonable (120s) y reintento cada 5s
- [ ] El deploy es idempotente (puede ejecutarse varias veces sin romper nada)

### scripts/discos.sh — STORAGE
Debe hacer en orden:
```
1. apt install -y mdadm tgt
2. Esperar a que los 4 discos extra estén visibles (ls /dev/sd{c,d,e,f})
3. mdadm --create /dev/md0 --level=5 --raid-devices=4 /dev/sdc /dev/sdd /dev/sde /dev/sdf
4. Guardar configuración: mdadm --detail --scan >> /etc/mdadm/mdadm.conf
5. Crear target iSCSI con tgtadm:
   - IQN: iqn.2025-01.es.uvigo:cda.discos.webcluster
   - backing-store: /dev/md0
   - ACL: solo 10.10.10.11 y 10.10.10.22
   - CHAP: usuario cda, password cdapass
6. Persistir config: tgt-admin --dump > /etc/tgt/conf.d/webcluster.conf
7. systemctl enable --now tgt
```

Checklist:
- [ ] `set -e` al inicio
- [ ] Detecta dinámicamente los discos extra (no hardcodea /dev/sdc asumiendo que es el correcto)
- [ ] Verifica que /dev/md0 está activo antes de configurar el target
- [ ] El target iSCSI persiste tras reinicio

### scripts/initiator.sh — APACHE1 y APACHE2
Recibe el número de nodo como `$1` (1 para APACHE1, 2 para APACHE2).
```
1. apt install -y open-iscsi
2. systemctl enable --now iscsid
3. iscsiadm -m discovery -t sendtargets -p 10.10.10.33
4. iscsiadm -m node --login
5. Verificar que aparece un nuevo disco (sdb o similar) con lsblk
```

Checklist:
- [ ] Un único script parametrizado, no dos scripts duplicados
- [ ] `set -e` al inicio
- [ ] Detecta dinámicamente el nombre del disco iSCSI conectado con lsblk

### scripts/apache.sh — APACHE1 (formateador + configurador)
```
1. apt install -y ocfs2-tools apache2 php libapache2-mod-php
2. Escribir /etc/ocfs2/cluster.conf (los dos nodos: apache1 y apache2)
3. o2cb register-cluster webcluster
4. systemctl enable --now o2cb ocfs2
5. Detectar dinámicamente el disco iSCSI (lsblk, excluir sda y sdb-swap)
6. mkfs.ocfs2 -L "webdata" --cluster-name=webcluster /dev/<disco_iscsi>
7. mkdir -p /mnt/webdata
8. Montar: mount -t ocfs2 /dev/<disco_iscsi> /mnt/webdata
9. Añadir a fstab con _netdev,noacl
10. Crear /mnt/webdata/index.php con contenido dinámico:
    <?php
    header('Content-Type: text/plain');
    echo "Servidor: " . $_SERVER['SERVER_ADDR'] . "\n";
    echo "Hora:     " . date('H:i:s') . "\n";
    echo "Nodo:     " . gethostname() . "\n";
    ?>
11. Crear VirtualHost en /etc/apache2/sites-available/webcluster.conf
    con DocumentRoot /mnt/webdata
12. a2dissite 000-default.conf
13. a2ensite webcluster.conf
14. systemctl enable --now apache2
```

Checklist:
- [ ] `set -e` al inicio
- [ ] NUNCA monta nada sobre /var/www/html
- [ ] El index.php usa $_SERVER['SERVER_ADDR'] (no texto estático)
- [ ] Detecta el disco iSCSI dinámicamente con lsblk

### scripts/apache2.sh — APACHE2 (solo monta, no formatea)
```
1. apt install -y ocfs2-tools apache2 php libapache2-mod-php
2. Escribir /etc/ocfs2/cluster.conf (idéntico al de APACHE1)
3. o2cb register-cluster webcluster
4. systemctl enable --now o2cb ocfs2
5. Detectar dinámicamente el disco iSCSI
6. mkdir -p /mnt/webdata
7. Montar: mount -t ocfs2 /dev/<disco_iscsi> /mnt/webdata
   (NO mkfs.ocfs2 — el FS ya está creado por APACHE1)
8. Añadir a fstab con _netdev,noacl
9. Crear VirtualHost idéntico al de APACHE1
10. a2dissite 000-default.conf + a2ensite webcluster.conf
11. systemctl enable --now apache2
```

Checklist:
- [ ] `set -e` al inicio
- [ ] NO ejecuta mkfs.ocfs2 (destruiría el FS creado por APACHE1)
- [ ] El index.php NO se crea aquí (ya existe en el disco compartido)

### scripts/balanceador.sh — BALANCEADOR
```
1. apt install -y nginx
2. rm -f /etc/nginx/sites-enabled/default
3. Escribir /etc/nginx/conf.d/balanceo_cda.conf con upstream round-robin
   apuntando a 10.10.10.11:80 y 10.10.10.22:80
4. nginx -t   (verificar sintaxis antes de reiniciar)
5. systemctl enable --now nginx
```

Checklist:
- [ ] `set -e` al inicio
- [ ] Verifica sintaxis con `nginx -t` antes de activar
- [ ] No usa sites-enabled (usa conf.d para evitar conflictos)

---

## FASE 2 — GUIÓN DE PRUEBAS

Crea un fichero `GUION_PRUEBAS.md` en la raíz del proyecto con los siguientes
apartados, cada uno con los comandos exactos a ejecutar y la salida esperada:

### 2.1 Verificación de RAID5 en STORAGE
```bash
# SSH a STORAGE
sshpass -p "purple" ssh -p 2226 root@$GW "cat /proc/mdstat"
# Salida esperada: md0 activo, nivel raid5, 4 discos, 0 failed
```

### 2.2 Verificación de iSCSI conectado
```bash
# En APACHE1 y APACHE2
sshpass -p "purple" ssh -p 2223 root@$GW "iscsiadm -m session"
sshpass -p "purple" ssh -p 2224 root@$GW "iscsiadm -m session"
# Salida esperada: sesión activa hacia 10.10.10.33
```

### 2.3 Verificación de OCFS2 montado
```bash
sshpass -p "purple" ssh -p 2223 root@$GW "mount | grep ocfs2"
sshpass -p "purple" ssh -p 2224 root@$GW "mount | grep ocfs2"
# Salida esperada: /mnt/webdata montado como ocfs2
```

### 2.4 Prueba de fichero compartido real
```bash
# Crear fichero desde APACHE1, leer desde APACHE2
sshpass -p "purple" ssh -p 2223 root@$GW \
    "echo 'prueba_compartida' > /mnt/webdata/test_compartido.txt"
sshpass -p "purple" ssh -p 2224 root@$GW \
    "cat /mnt/webdata/test_compartido.txt"
# Salida esperada: "prueba_compartida"
```

### 2.5 Prueba de balanceo dinámico (LA PRUEBA PRINCIPAL)
```bash
# Desde CLIENTE, 6 peticiones consecutivas
sshpass -p "purple" ssh -p 2222 root@$GW \
    "for i in \$(seq 1 6); do curl -s http://193.147.87.47/; echo '---'; done"
# Salida esperada: alternancia entre Servidor: 10.10.10.11 y 10.10.10.22
# con el mismo fichero (mismo contenido PHP, diferente IP de servidor)
```

### 2.6 Prueba de tolerancia a fallos
```bash
# Apagar APACHE1, comprobar que el servicio sigue
/mnt/c/Program\ Files/Oracle/VirtualBox/VBoxManage.exe controlvm APACHE1_cda poweroff
sshpass -p "purple" ssh -p 2222 root@$GW \
    "for i in \$(seq 1 4); do curl -s http://193.147.87.47/; echo '---'; done"
# Salida esperada: todas las respuestas desde 10.10.10.22 (APACHE2 aguanta solo)
```

---

## FASE 3 — MEMORIA EN WORD (.docx → PDF)

Genera `memoria_CDA11.docx`. Usa estilos de Word consistentes. Sin párrafos
vacíos para crear espacio (usa espaciado de estilo). Márgenes uniformes.

### Estructura obligatoria

#### Portada
- Título: "Memoria: Clúster Web de Alta Disponibilidad"
- Asignatura: Centro de Datos
- ID: CDA-11
- Autores: Alberto Andrés Faublak Álvarez y Francisco Javier Vargas Valverde
- Fecha: Curso 2025/2026

#### Índice automático (generado por estilos de Word)

#### 1. Marco Teórico
Desarrolla con profundidad técnica real cada tecnología usada.
Sub-secciones obligatorias:
- 1.1 Administración GNU/Linux y gestión de dispositivos
- 1.2 Gestión avanzada del almacenamiento: LVM y RAID
- 1.3 Almacenamiento en red: iSCSI y OCFS2
- 1.4 Balanceo de carga a nivel de aplicación: NGINX
- 1.5 Alta disponibilidad y tolerancia a fallos

#### 2. Descripción del Escenario
- Diagrama de arquitectura de red (tabla o figura clara)
- Tabla de VMs con IPs, hostname y función
- Descripción de las dos VLANs y por qué están separadas

#### 3. Entorno de Pruebas
- Descripción de VirtualBox + WSL2 como plataforma
- Explicación de cómo funciona el sistema DSBOX de la imagen base
- Cómo se valida el funcionamiento (prueba dinámica con index.php)
  **Enfatizar:** el mismo fichero PHP se sirve desde ambos nodos porque
  vive en el disco compartido OCFS2/iSCSI — no son copias locales

#### 4. Script de Inicialización
- Explicación del enfoque IaC (Infraestructura como Código)
- Árbol de dependencias y orden de ejecución
- **Incluir íntegros** todos los scripts con bloques de código formateados:
  - `deploy.sh` completo
  - `scripts/discos.sh` completo
  - `scripts/initiator.sh` completo
  - `scripts/apache.sh` completo
  - `scripts/apache2.sh` completo
  - `scripts/balanceador.sh` completo
- Para cada script, una breve explicación de qué hace cada bloque relevante

#### 5. Herramientas y Tecnologías
Lista con descripción técnica concreta (no definiciones de Wikipedia):
- VirtualBox + VBoxManage
- Bash + sshpass + netcat
- NGINX (proxy inverso, upstream, round-robin)
- Apache2 + PHP
- mdadm (RAID5 por software)
- tgt (iSCSI target)
- open-iscsi (iSCSI initiator)
- ocfs2-tools + o2cb

#### 6. Desarrollo del Trabajo
- Secuencia de comandos de despliegue
- Errores encontrados durante el desarrollo y cómo se resolvieron
  (mencionar: UUIDs duplicados en VDI, timeout SSH en WSL2 por Hyper-V,
  colapso I/O al arrancar 5 VMs simultáneamente)

#### 7. Capturas del Funcionamiento
Para cada captura, incluir título, descripción y qué demuestra:
- CAP_1: VirtualBox con los 5 nodos encendidos
- CAP_2: Terminal con deploy.sh finalizado, mostrando los 6 curl alternando IPs
- CAP_3: Navegador resolviendo http://193.147.87.47/ (respuesta del index.php)
- CAP_4: SSH en STORAGE → `cat /proc/mdstat` mostrando md0 con 4 discos RAID5
- CAP_5: SSH en APACHE1 y APACHE2 → `mount | grep ocfs2` mostrando /mnt/webdata

#### 8. Conclusiones
Reflexión técnica real sobre lo aprendido. Mínimo 3 párrafos sobre:
- Qué demuestra este proyecto sobre GNU/Linux en entornos de datacenter
- Qué fue lo más desafiante técnicamente y cómo se resolvió
- Qué se haría diferente o cómo se escalaría en producción real

#### 9. Bibliografía
**Formato IEEE obligatorio** con número de referencia y fecha de último acceso.
Ejemplo de formato correcto:
```
[1] Oracle, "VirtualBox User Manual — VBoxManage", Oracle Corporation,
    https://www.virtualbox.org/manual/ch08.html, Accedido: 01/06/2026.

[2] The Linux RAID Wiki, "A guide to mdadm", kernel.org,
    https://raid.wiki.kernel.org/index.php/A_guide_to_mdadm,
    Accedido: 01/06/2026.
```
Incluir mínimo 8 referencias cubriendo: VirtualBox, mdadm, tgt/iSCSI,
open-iscsi, OCFS2, NGINX, Apache2, DSBOX/material de la asignatura.

---

## FASE 4 — PRESENTACIÓN (.pptx)

Genera `presentacion_CDA11.pptx`. Una idea técnica por diapositiva.
Capturas recortadas al elemento relevante. Texto mínimo.

### Estructura slide a slide

| Slide | Título | Contenido | Captura sugerida |
|-------|--------|-----------|-----------------|
| 1 | Portada | Título + autores + asignatura + curso | — |
| 2 | El problema que resolvemos | Qué pasa si un servidor web cae + cómo lo prevenimos | Diagrama simple SPF vs HA |
| 3 | Arquitectura general | Diagrama de las 5 VMs y las 2 VLANs | Diagrama de red |
| 4 | Almacenamiento: RAID5 | Por qué RAID5, qué protege, qué no protege | Salida de /proc/mdstat |
| 5 | Red SAN: iSCSI | Cómo el disco del STORAGE llega a los Apaches | Diagrama iSCSI target/initiator |
| 6 | Disco compartido: OCFS2 | Por qué no vale ext4 para esto, qué hace OCFS2 | Salida de mount en ambos nodos |
| 7 | Balanceo: NGINX round-robin | Cómo reparte las peticiones, qué es round-robin | Config de nginx, flecha entre nodos |
| 8 | La prueba clave | index.php dinámico, mismo fichero, IP alternante | 6 curl mostrando alternancia |
| 9 | Tolerancia a fallos | Apagar APACHE1, el servicio sigue con APACHE2 | curl tras apagar nodo |
| 10 | Infraestructura como Código | Un solo ./deploy.sh despliega todo | Terminal con deploy.sh corriendo |
| 11 | Conclusiones | 3 puntos clave aprendidos | — |

### Notas del presentador
Incluir notas bajo cada slide con:
- Qué decir exactamente en ese slide (2-4 frases)
- A qué aspecto técnico hacer énfasis
- Qué pregunta del tribunal podría venir y cómo responderla

---

## FASE 5 — VERIFICACIÓN FINAL

Antes de declarar el trabajo terminado, comprueba:

- [ ] `deploy.sh` tiene `set -e` y mensajes de progreso
- [ ] Ningún script usa `127.0.0.1` (debe usar `$GW`)
- [ ] `index.php` usa `$_SERVER['SERVER_ADDR']` (no texto estático)
- [ ] OCFS2 se monta en `/mnt/webdata` (no en `/var/www/html`)
- [ ] `apache2.sh` NO tiene `mkfs.ocfs2`
- [ ] `initiator.sh` es uno solo y parametrizado
- [ ] La memoria incluye TODOS los scripts íntegros
- [ ] La bibliografía tiene formato IEEE con fechas de acceso
- [ ] Ningún párrafo vacío en la memoria (todo con estilos)
- [ ] Cada slide de la presentación tiene notas del presentador
- [ ] El guión de pruebas cubre los 6 apartados descritos en la Fase 2

---

## ENTREGABLES FINALES ESPERADOS

Al terminar, debes haber producido o verificado estos ficheros:

```
/
├── deploy.sh                    ← Revisado y corregido
├── scripts/
│   ├── discos.sh                ← Revisado y corregido
│   ├── initiator.sh             ← Revisado y corregido
│   ├── apache.sh                ← Revisado y corregido
│   ├── apache2.sh               ← Revisado y corregido
│   └── balanceador.sh           ← Revisado y corregido
├── GUION_PRUEBAS.md             ← NUEVO — creado en Fase 2
├── memoria_CDA11.docx           ← NUEVO — creado en Fase 3
├── presentacion_CDA11.pptx      ← NUEVO — creado en Fase 4
├── README_BEFORE_DO_ANYTHING.md ← No modificar
└── README.md                    ← Este fichero, no modificar
```
