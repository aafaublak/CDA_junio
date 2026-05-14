#!/bin/bash
# =============================================================================
# initiator.sh — iSCSI Initiator + OCFS2 pre-configuración
# Parametrizado: $1 = "apache1" | "apache2" | "1" | "2"
#
# IMPORTANTE: Instala paquetes y arranca o2cb, pero NO monta el disco.
# El montaje ocurre en apache.sh / apache2.sh, una vez ambos nodos tengan
# o2cb activo (necesario para quórum OCFS2 de 2 nodos).
# =============================================================================
set -euo pipefail

ARG="${1:?ERROR: Se requiere argumento: 1|2 o apache1|apache2}"
case "$ARG" in
    1|apache1) NODO="apache1" ;;
    2|apache2) NODO="apache2" ;;
    *) echo "ERROR: argumento '$ARG' no válido. Usa 1|2 o apache1|apache2"; exit 1 ;;
esac

readonly NODO
readonly IQN="iqn.2025-01.es.uvigo:cda.discos.webcluster"
readonly STORAGE_IP="10.10.10.33"
readonly CLUSTER_NAME="webcluster"

echo ">>> [$NODO] Instalando paquetes (open-iscsi, ocfs2-tools, apache2, php)..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq open-iscsi ocfs2-tools apache2 php libapache2-mod-php

# ---------------------------------------------------------------------------
# iSCSI Initiator
# ---------------------------------------------------------------------------
echo ">>> [$NODO] Configurando IQN del iniciador..."
echo "InitiatorName=iqn.2025-01.es.uvigo:cda.$NODO" > /etc/iscsi/initiatorname.iscsi

systemctl enable iscsid
systemctl restart iscsid

echo ">>> [$NODO] Descubriendo target iSCSI en $STORAGE_IP..."
iscsiadm -m discovery -t sendtargets -p "$STORAGE_IP"

# Configurar CHAP por nodo (más fiable que iscsid.conf en open-iscsi moderno)
echo ">>> [$NODO] Configurando autenticación CHAP por nodo..."
iscsiadm -m node -T "$IQN" -p "$STORAGE_IP" --op update \
    -n node.session.auth.authmethod -v CHAP
iscsiadm -m node -T "$IQN" -p "$STORAGE_IP" --op update \
    -n node.session.auth.username -v cda
iscsiadm -m node -T "$IQN" -p "$STORAGE_IP" --op update \
    -n node.session.auth.password -v cdapass
iscsiadm -m node -T "$IQN" -p "$STORAGE_IP" --op update \
    -n node.startup -v automatic

echo ">>> [$NODO] Conectando al target $IQN..."
iscsiadm -m node -T "$IQN" -p "$STORAGE_IP" -l

sleep 3
udevadm settle
DISCO_ISCSI=$(iscsiadm -m session -P 3 | awk '/Attached scsi disk/ {print "/dev/"$4; exit}')
if [ -z "$DISCO_ISCSI" ]; then
    echo "ERROR: No se ha podido detectar el disco iSCSI conectado."
    iscsiadm -m session -P 3 || true
    exit 1
fi
echo ">>> [$NODO] Disco iSCSI detectado: $DISCO_ISCSI"
lsblk "$DISCO_ISCSI" || true

# ---------------------------------------------------------------------------
# OCFS2 — Pre-configuración del clúster (sin montar aún)
# ---------------------------------------------------------------------------
echo ">>> [$NODO] Configurando clúster OCFS2 ($CLUSTER_NAME)..."
mkdir -p /etc/ocfs2

cat > /etc/ocfs2/cluster.conf << CLUSTEREOF
cluster:
    node_count = 2
    name = $CLUSTER_NAME

node:
    ip_port = 7777
    ip_address = 10.10.10.11
    number = 0
    name = apache1
    cluster = $CLUSTER_NAME

node:
    ip_port = 7777
    ip_address = 10.10.10.22
    number = 1
    name = apache2
    cluster = $CLUSTER_NAME
CLUSTEREOF

echo ">>> [$NODO] Habilitando o2cb en el arranque..."
if grep -q '^O2CB_ENABLED=' /etc/default/o2cb 2>/dev/null; then
    sed -i 's/^O2CB_ENABLED=.*/O2CB_ENABLED=true/' /etc/default/o2cb
else
    echo "O2CB_ENABLED=true" >> /etc/default/o2cb
fi

if grep -q '^O2CB_BOOTCLUSTER=' /etc/default/o2cb 2>/dev/null; then
    sed -i "s/^O2CB_BOOTCLUSTER=.*/O2CB_BOOTCLUSTER=$CLUSTER_NAME/" /etc/default/o2cb
else
    echo "O2CB_BOOTCLUSTER=$CLUSTER_NAME" >> /etc/default/o2cb
fi

systemctl enable o2cb ocfs2
systemctl restart o2cb
sleep 2

# Registrar el clúster explícitamente
o2cb register-cluster "$CLUSTER_NAME" 2>/dev/null || true

echo ">>> [$NODO] Estado del clúster o2cb:"
o2cb list-clusters 2>/dev/null || true

echo ">>> [$NODO] Initiator + OCFS2 pre-config completados. Disco: $DISCO_ISCSI"
