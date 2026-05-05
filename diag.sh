#!/bin/bash
# =============================================================================
# diag.sh — Diagnóstico de conectividad SSH con las VMs
# Ejecutar con las VMs ya arrancadas para ver qué falla exactamente.
# Uso: ./diag.sh
# =============================================================================

HOST_IP=$(ip route show default | awk '/default/ {print $3}')
VM_PASS="purple"
VM_USER="root"

echo "Host IP (gateway WSL→Windows): $HOST_IP"
echo ""

declare -A VMS=(
    [STORAGE]=2226
    [APACHE1]=2223
    [APACHE2]=2224
    [BALANCEADOR]=2225
    [CLIENTE]=2222
)

for VM in STORAGE APACHE1 APACHE2 BALANCEADOR CLIENTE; do
    PUERTO=${VMS[$VM]}
    echo "════════════════════════════════════════"
    echo "  VM: $VM  →  $HOST_IP:$PUERTO"
    echo "════════════════════════════════════════"

    # 1. Test TCP puro
    echo -n "  [1] TCP nc -z ... "
    if nc -z -w 5 "$HOST_IP" "$PUERTO" 2>/dev/null; then
        echo "OK (puerto abierto)"
    else
        echo "FALLO (puerto cerrado o VM apagada)"
        echo ""
        continue
    fi

    # 2. ssh-keyscan — sshd respondiendo?
    echo -n "  [2] ssh-keyscan ... "
    KEYSCAN=$(ssh-keyscan -p "$PUERTO" -T 5 "$HOST_IP" 2>/dev/null)
    if echo "$KEYSCAN" | grep -q "^$HOST_IP"; then
        echo "OK — sshd activo"
        echo "      Host key: $(echo "$KEYSCAN" | awk '{print $2, substr($3,1,20)"..."}')"
    else
        echo "FALLO — sshd no responde aún (VM arrancando o sshd no instalado)"
        echo ""
        continue
    fi

    # 3. SSH verbose — qué pasa en el handshake completo?
    echo "  [3] Intento SSH verbose (primeras 30 líneas):"
    sshpass -p "$VM_PASS" ssh -v \
        -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o PasswordAuthentication=yes \
        -o PubkeyAuthentication=no \
        -o ConnectTimeout=10 \
        -o HostKeyAlgorithms=+ssh-rsa,+ssh-dss \
        -o KexAlgorithms=+diffie-hellman-group14-sha1,+diffie-hellman-group1-sha1 \
        -p "$PUERTO" "$VM_USER@$HOST_IP" "hostname && echo SSH_OK" 2>&1 | head -30

    echo ""
done

echo "════════════════════════════════════════"
echo "  Diagnóstico completado"
echo "════════════════════════════════════════"
