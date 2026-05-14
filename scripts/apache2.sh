#!/bin/bash
# =============================================================================
# apache2.sh — APACHE2: Montaje OCFS2 (sin formatear) + Apache + VirtualHost
# El sistema de ficheros ya fue formateado por apache.sh en APACHE1.
# Aquí únicamente se monta el FS compartido y se configura Apache para servirlo.
# NUNCA se ejecuta mkfs.ocfs2 desde aquí (destruiría el FS común).
# =============================================================================
set -euo pipefail

readonly MOUNT_POINT="/mnt/webdata"

echo ">>> [apache2] Detectando disco iSCSI dinámicamente..."
DISCO_ISCSI=$(iscsiadm -m session -P 3 | awk '/Attached scsi disk/ {print "/dev/"$4; exit}')
[ -n "$DISCO_ISCSI" ] || { echo "ERROR: No se encontró disco iSCSI activo."; exit 1; }
echo ">>> [apache2] Disco iSCSI: $DISCO_ISCSI"

# Verificación defensiva: el disco DEBE traer ya un FS OCFS2 creado por apache1.
FS_TYPE=$(blkid -o value -s TYPE "$DISCO_ISCSI" 2>/dev/null || echo "")
if [ "$FS_TYPE" != "ocfs2" ]; then
    echo "ERROR: $DISCO_ISCSI no contiene un FS OCFS2 (detectado: '$FS_TYPE')."
    echo "       APACHE1 debe haber ejecutado apache.sh ANTES que este script."
    exit 1
fi

# ---------------------------------------------------------------------------
# Esperar quórum del clúster OCFS2 antes de montar
# ---------------------------------------------------------------------------
echo ">>> [apache2] Esperando quórum del clúster OCFS2 (máx 90s)..."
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

echo ">>> [apache2] Montando $DISCO_ISCSI en $MOUNT_POINT (sin formatear)..."
mkdir -p "$MOUNT_POINT"

grep -q "$DISCO_ISCSI" /etc/fstab || \
    echo "$DISCO_ISCSI  $MOUNT_POINT  ocfs2  _netdev,noacl  0  0" >> /etc/fstab

mountpoint -q "$MOUNT_POINT" || mount -t ocfs2 "$DISCO_ISCSI" "$MOUNT_POINT"

echo ">>> [apache2] Sistema de ficheros OCFS2 montado:"
df -h "$MOUNT_POINT"

echo ">>> [apache2] Verificando acceso al contenido compartido (debe ver index.php):"
ls -la "$MOUNT_POINT/" || true

# ---------------------------------------------------------------------------
# VirtualHost de Apache idéntico al de APACHE1 (sirve el mismo /mnt/webdata)
# ---------------------------------------------------------------------------
echo ">>> [apache2] Configurando VirtualHost de Apache..."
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

echo ">>> [apache2] Verificando que Apache sirve el contenido compartido..."
curl -s http://localhost/ | head -10 || true

echo ">>> [apache2] Configuración completada con éxito."
