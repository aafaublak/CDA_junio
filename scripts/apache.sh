#!/bin/bash
# =============================================================================
# apache.sh — APACHE1: Formateo OCFS2 + montaje + Apache + index.php dinámico
# Solo se ejecuta en APACHE1. En este punto, initiator.sh ya habrá arrancado
# o2cb en AMBOS nodos, satisfaciendo el quórum de 2 para OCFS2.
# =============================================================================
set -euo pipefail

readonly MOUNT_POINT="/mnt/webdata"

echo ">>> [apache1] Detectando disco iSCSI dinámicamente..."
DISCO_ISCSI=$(iscsiadm -m session -P 3 | awk '/Attached scsi disk/ {print "/dev/"$4; exit}')
[ -n "$DISCO_ISCSI" ] || { echo "ERROR: No se encontró disco iSCSI activo."; exit 1; }
echo ">>> [apache1] Disco iSCSI: $DISCO_ISCSI"

# ---------------------------------------------------------------------------
# Formateo OCFS2 (idempotente: solo si todavía no hay un FS OCFS2)
# ---------------------------------------------------------------------------
FS_TYPE=$(blkid -o value -s TYPE "$DISCO_ISCSI" 2>/dev/null || echo "")
if [ "$FS_TYPE" = "ocfs2" ]; then
    echo ">>> [apache1] $DISCO_ISCSI ya tiene un FS OCFS2 — omitiendo mkfs."
else
    echo ">>> [apache1] Formateando $DISCO_ISCSI con OCFS2 (cluster=webcluster)..."
    mkfs.ocfs2 --force -L webdata --cluster-name=webcluster -N 4 "$DISCO_ISCSI"
fi

# ---------------------------------------------------------------------------
# Esperar quórum del clúster OCFS2 antes de montar
# ---------------------------------------------------------------------------
echo ">>> [apache1] Esperando quórum del clúster OCFS2 (máx 90s)..."
_ocfs2_ok=0
for _i in $(seq 1 18); do
    if o2cb list-clusters 2>/dev/null | grep -q "webcluster"; then
        echo "    Clúster webcluster registrado."
        _ocfs2_ok=1
        break
    fi
    echo "    Esperando o2cb... (intento $_i/18)"
    sleep 5
done
[ "$_ocfs2_ok" = "1" ] || echo "WARNING: o2cb no registró el clúster a tiempo, intentando montar de todos modos..."

echo ">>> [apache1] Montando $DISCO_ISCSI en $MOUNT_POINT..."
mkdir -p "$MOUNT_POINT"

grep -q "$DISCO_ISCSI" /etc/fstab || \
    echo "$DISCO_ISCSI  $MOUNT_POINT  ocfs2  _netdev,noacl  0  0" >> /etc/fstab

mountpoint -q "$MOUNT_POINT" || mount -t ocfs2 "$DISCO_ISCSI" "$MOUNT_POINT"

echo ">>> [apache1] Sistema de ficheros OCFS2 montado:"
df -h "$MOUNT_POINT"

# ---------------------------------------------------------------------------
# index.php DINÁMICO en el almacenamiento compartido
# ---------------------------------------------------------------------------
echo ">>> [apache1] Creando index.php dinámico en el almacenamiento compartido..."
cat > "$MOUNT_POINT/index.php" << 'PHP'
<?php
header('Content-Type: text/plain; charset=utf-8');
echo "========================================\n";
echo "   CLUSTER WEB - PRUEBA DE BALANCEO    \n";
echo "========================================\n";
echo "Servidor (IP):   " . $_SERVER['SERVER_ADDR'] . "\n";
echo "Nodo (hostname): " . gethostname() . "\n";
echo "Hora actual:     " . date('Y-m-d H:i:s') . "\n";
echo "========================================\n";
echo "Almacenamiento: iSCSI + OCFS2 (RAID5)   \n";
echo "Balanceador:    NGINX Round-Robin       \n";
echo "========================================\n";
PHP

if [ -f /tmp/monitor.php ]; then
    echo ">>> [apache1] Copiando monitor.php al almacenamiento compartido..."
    cp /tmp/monitor.php "$MOUNT_POINT/monitor.php"
fi

chown -R www-data:www-data "$MOUNT_POINT"
echo ">>> [apache1] Contenido web en $MOUNT_POINT:"
ls -lh "$MOUNT_POINT/"

# ---------------------------------------------------------------------------
# VirtualHost de Apache apuntando al disco compartido
# ---------------------------------------------------------------------------
echo ">>> [apache1] Configurando VirtualHost de Apache..."
cat > /etc/apache2/sites-available/webcluster.conf << 'VHOSTEOF'
<VirtualHost *:80>
    ServerName webcluster
    DocumentRoot /mnt/webdata

    DirectoryIndex index.php index.html

    <Directory /mnt/webdata>
        Options -Indexes +FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>

    ErrorLog  ${APACHE_LOG_DIR}/error_webcluster.log
    CustomLog ${APACHE_LOG_DIR}/access_webcluster.log combined
</VirtualHost>
VHOSTEOF

a2dissite 000-default.conf 2>/dev/null || true
a2ensite webcluster.conf
systemctl enable apache2
systemctl reload apache2 || systemctl restart apache2

echo ">>> [apache1] Verificando que Apache sirve el contenido..."
curl -s http://localhost/ | head -10 || true

echo ">>> [apache1] Configuración completada con éxito."
