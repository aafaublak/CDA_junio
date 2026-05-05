#!/bin/bash
# =============================================================================
# discos.sh — STORAGE: RAID5 (mdadm) + iSCSI Target (tgt)
# Se ejecuta en la VM STORAGE vía SSH desde deploy.sh.
#
# Estrategia:
#   1. Instala mdadm y tgt.
#   2. Detecta dinámicamente los discos extra (NO hardcodea sdc/sdd/sde/sdf):
#      lsblk filtrando los discos sin particiones, sin punto de montaje y
#      excluyendo los del SO (sda) y la swap (sdb). Esto evita errores si
#      VirtualBox renombrase los puertos.
#   3. Crea el RAID5 sobre /dev/md0 con esos 4 discos y espera la sincronización.
#   4. Persiste la configuración en mdadm.conf y actualiza el initramfs.
#   5. Configura el target iSCSI con tgt y CHAP, restringido por ACL a las
#      IPs de los Apaches, y deja /etc/tgt/conf.d/webcluster.conf persistente.
# =============================================================================
set -euo pipefail

readonly IQN="iqn.2025-01.es.uvigo:cda.discos.webcluster"
readonly CHAP_USER="cda"
readonly CHAP_PASS="cdapass"
readonly APACHE1_IP="10.10.10.11"
readonly APACHE2_IP="10.10.10.22"

echo ">>> [discos] Instalando mdadm y tgt..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq mdadm tgt

# ---------------------------------------------------------------------------
# Detección dinámica de discos para el RAID5
# ---------------------------------------------------------------------------
echo ">>> [discos] Detectando dinámicamente los discos disponibles para RAID..."

udevadm settle
sleep 2

# Discos tipo "disk" sin particiones, sin punto de montaje, excluyendo sda y sdb.
mapfile -t RAID_DISKS < <(lsblk -ndo NAME,TYPE,SIZE,MOUNTPOINT | \
    awk '$2=="disk" && $4=="" {print "/dev/"$1}' | \
    grep -vE '/dev/(sda|sdb)$' | sort)

if [ "${#RAID_DISKS[@]}" -lt 4 ]; then
    echo "ERROR: No se han detectado al menos 4 discos extra para el RAID5."
    lsblk -ndo NAME,TYPE,SIZE,MOUNTPOINT
    exit 1
fi

RAID_DISKS=("${RAID_DISKS[@]:0:4}")
echo ">>> [discos] Discos seleccionados para el RAID5: ${RAID_DISKS[*]}"

# ---------------------------------------------------------------------------
# Idempotencia: si ya existe /dev/md0, lo reutilizamos
# ---------------------------------------------------------------------------
if [ -b /dev/md0 ]; then
    echo ">>> [discos] /dev/md0 ya existe, omitiendo creación del RAID5."
else
    echo ">>> [discos] Creando RAID5 en /dev/md0 con: ${RAID_DISKS[*]}"
    yes | mdadm --create /dev/md0 --level=5 --raid-devices=4 "${RAID_DISKS[@]}"
fi

echo ">>> [discos] Esperando sincronización del array RAID5..."
while grep -qE "resync|recovery|check" /proc/mdstat 2>/dev/null; do
    pct=$(grep -oP '\d+(\.\d+)?%' /proc/mdstat | head -1 || echo "?%")
    echo "    Progreso RAID: $pct — esperando..."
    sleep 5
done
udevadm settle

if ! grep -q "active raid5" /proc/mdstat; then
    echo "ERROR: /dev/md0 no está activo o no es RAID5. Estado actual:"
    cat /proc/mdstat
    exit 1
fi

echo ">>> [discos] Estado final del RAID:"
cat /proc/mdstat

echo ">>> [discos] Persistiendo configuración RAID en /etc/mdadm/mdadm.conf..."
mkdir -p /etc/mdadm
grep -q "md0" /etc/mdadm/mdadm.conf 2>/dev/null || \
    mdadm --detail --scan >> /etc/mdadm/mdadm.conf
update-initramfs -u -k all 2>/dev/null || true

# ---------------------------------------------------------------------------
# Configuración del target iSCSI con tgt
# ---------------------------------------------------------------------------
echo ">>> [discos] Configurando iSCSI Target persistente en /etc/tgt/conf.d/..."

mkdir -p /etc/tgt/conf.d
cat > /etc/tgt/conf.d/webcluster.conf << EOF
<target $IQN>
    backing-store /dev/md0
    initiator-address $APACHE1_IP
    initiator-address $APACHE2_IP
    incominguser $CHAP_USER $CHAP_PASS
</target>
EOF

systemctl enable tgt
systemctl restart tgt

echo ">>> [discos] Targets iSCSI activos:"
tgtadm --lld iscsi --mode target --op show

echo ">>> [discos] STORAGE configurado correctamente."
