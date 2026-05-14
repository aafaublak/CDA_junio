#!/bin/bash
# =============================================================================
# deploy.sh — Orquestador Principal del Clúster Web
# Proyecto CDA ID-11: NGINX + iSCSI/RAID5 + OCFS2 — ESEI, Uvigo 2025/26
# Autores: Alberto Andrés Faublak Álvarez / Francisco Javier Vargas Valverde
# =============================================================================
set -Eeuo pipefail

# Trap: muestra la línea y el comando exacto que falla (esencial para depuración)
trap 'echo "══ ERROR CATCH: Línea $LINENO — Comando falló: ${BASH_COMMAND} — Salida: $?" >&2' ERR

# Activar set -x solo si DEBUG=1 (modo verboso opcional)
[ "${DEBUG:-0}" = "1" ] && set -x

# --- Modo de ejecución ---
# --reuse : salta creación de VMs — usa las que ya están corriendo (~5 min)
# --clean : fuerza borrado y recreación completa aunque las VMs existan (por defecto)
REUSE=0
for _arg in "$@"; do
    case "$_arg" in
        --reuse|-r) REUSE=1 ;;
        --clean|-c) REUSE=0 ;;
    esac
done
if [ "$REUSE" = "1" ]; then
    echo "  ▸ MODO --reuse: se reutilizan las VMs existentes (sin recrear)"
else
    echo "  ▸ MODO normal: limpieza y recreación completa de VMs"
fi

# --- Constantes de entorno ---
readonly VBOX="/mnt/c/Program Files/Oracle/VirtualBox/VBoxManage.exe"
readonly WSL="/mnt/c/Users/faubl/CDA2526"
readonly WIN="C:\\Users\\faubl\\CDA2526"
readonly HOST_IP=$(ip route show default | awk '/default/ {print $3}')
readonly URL_BASE="http://cda.drordas.info"
readonly ID="cda"
readonly VM_USER="root"
readonly VM_PASS="purple"

# Puertos NAT para SSH desde el host
readonly P_CLIENTE=2222
readonly P_APACHE1=2223
readonly P_APACHE2=2224
readonly P_BALANCEADOR=2225
readonly P_STORAGE=2226

# =============================================================================
# HELPERS
# =============================================================================

log()  { echo "    $*"; }
step() { echo; echo "══════════════════════════════════════════════════════════════"; echo "  ▸ $*"; echo "══════════════════════════════════════════════════════════════"; }

SSH_OPTS=(
    -o StrictHostKeyChecking=no
    -o UserKnownHostsFile=/dev/null
    -o PasswordAuthentication=yes
    -o PubkeyAuthentication=no
    -o ConnectTimeout=10
    -o ServerAliveInterval=10
    -o ServerAliveCountMax=3
    -o HostKeyAlgorithms=+ssh-rsa,+ssh-dss
    -o KexAlgorithms=+diffie-hellman-group14-sha1,+diffie-hellman-group1-sha1
    -o Ciphers=+aes128-cbc,+3des-cbc
)

esperar_ssh() {
    local puerto=$1 maquina=$2
    local i=0 t_inicio t_ahora segundos
    t_inicio=$(date +%s)
    { set +x; } 2>/dev/null

    echo ""
    echo ">>> [$maquina] Esperando sshd en $HOST_IP:$puerto"
    echo "    (La imagen DSBOX puede tardar 5-10 min en primer arranque — sé paciente)"

    # NOTA: ssh-keyscan con puerto no estándar devuelve "[IP]:PUERTO ssh-rsa ..."
    # (con corchetes), por lo que grep "^$HOST_IP" NUNCA coincide. Se usa "grep -q ."
    # que simplemente detecta cualquier salida — lo que ocurre solo cuando SSH está up.
    until ssh-keyscan -p "$puerto" -T 5 "$HOST_IP" 2>/dev/null | grep -q .; do
        t_ahora=$(date +%s)
        segundos=$(( t_ahora - t_inicio ))
        printf "\r    [%3ds] Esperando sshd en %s..." "$segundos" "$maquina"
        sleep 5; i=$((i+1))
        if [ "$i" -ge 144 ]; then   # 144 × 5s = 12 min timeout
            echo ""
            echo "  ══ TIMEOUT (12 min) esperando sshd de $maquina ══"
            echo "  Comprueba que la VM está arrancada y que el puerto NAT $puerto"
            echo "  es accesible desde WSL2: nc -zv $HOST_IP $puerto"
            exit 1
        fi
    done
    t_ahora=$(date +%s)
    echo ""
    echo "    [OK] sshd activo en $maquina ($(( t_ahora - t_inicio ))s de espera)"

    i=0
    until sshpass -p "$VM_PASS" ssh "${SSH_OPTS[@]}" \
            -p "$puerto" "$VM_USER@$HOST_IP" "exit" 2>/dev/null; do
        printf "    Auth fallida (intento %d) — reintentando...\n" "$((i+1))"
        sleep 5; i=$((i+1))
        [ "$i" -lt 24 ] || { echo "TIMEOUT autenticando en $maquina"; exit 1; }
    done
    echo "    [OK] Autenticación OK — $maquina lista"

    [ "${DEBUG:-0}" = "1" ] && { set -x; } 2>/dev/null
}

# Copia un script local a /tmp en la VM y lo ejecuta con argumentos opcionales
ejecutar_en() {
    local puerto=$1 script=$2; shift 2
    local nombre; nombre=$(basename "$script")
    log "↳ Desplegando $nombre en puerto $puerto ${*:+(args: $*)}..."
    sshpass -p "$VM_PASS" scp "${SSH_OPTS[@]}" -P "$puerto" \
        "$script" "$VM_USER@$HOST_IP:/tmp/$nombre"
    sshpass -p "$VM_PASS" ssh "${SSH_OPTS[@]}" -p "$puerto" \
        "$VM_USER@$HOST_IP" \
        "sed -i 's/\r\$//' /tmp/$nombre; bash /tmp/$nombre $*; rm -f /tmp/$nombre"
}

vm_existe()   { "$VBOX" showvminfo "$1" &>/dev/null; }
vm_corriendo(){ "$VBOX" showvminfo "$1" 2>/dev/null | grep -q "State:.*running"; }
prop()        { "$VBOX" guestproperty set "$1" "$2" "$3"; }

crear_vm_base() {
    local mv=$1 portcount=${2:-4}
    "$VBOX" createvm --name "$mv" --basefolder "$WIN" --register --ostype Debian_64 >/dev/null
    "$VBOX" modifyvm "$mv" --cpus 2 --memory 512 >/dev/null
    "$VBOX" storagectl "$mv" --name "SATA_$mv" --add sata --portcount "$portcount" >/dev/null
    "$VBOX" storageattach "$mv" --storagectl "SATA_$mv" --port 0 --device 0 --type hdd \
        --medium "$WIN\\base_cda.vdi" >/dev/null
    "$VBOX" storageattach "$mv" --storagectl "SATA_$mv" --port 1 --device 0 --type hdd \
        --medium "$WIN\\swap1GB.vdi" >/dev/null
}

# =============================================================================
# FASE 0.5 — Limpieza preventiva (solo en modo normal, no en --reuse)
# =============================================================================
if [ "$REUSE" = "0" ]; then
    step "FASE 0.5 — Limpieza preventiva de máquinas rotas"
    for mvs in "CLIENTE_$ID" "BALANCEADOR_$ID" "APACHE1_$ID" "APACHE2_$ID" "STORAGE_$ID"; do
        if vm_existe "$mvs"; then
            log "Forzando borrado de VM previa: $mvs..."
            "$VBOX" controlvm "$mvs" poweroff >/dev/null 2>&1 || true
            "$VBOX" unregistervm "$mvs" --delete >/dev/null 2>&1 || true
        fi
        rm -rf "$WSL/$mvs" 2>/dev/null || true
    done
else
    step "FASE 0.5 — SALTADA (--reuse): se conservan las VMs existentes"
    # Verificar que las VMs necesarias existen
    _todas_ok=1
    for mvs in "APACHE1_$ID" "APACHE2_$ID" "STORAGE_$ID" "BALANCEADOR_$ID"; do
        if vm_existe "$mvs"; then
            log "  ✓ $mvs existe"
        else
            log "  ✗ $mvs NO existe — ejecuta sin --reuse para crearla"
            _todas_ok=0
        fi
    done
    [ "$_todas_ok" = "1" ] || { echo "ERROR: Faltan VMs. Ejecuta sin --reuse primero."; exit 1; }
fi

# =============================================================================
# FASE 0 — Imágenes base (solo en modo normal)
# =============================================================================
if [ "$REUSE" = "1" ]; then
    step "FASE 0 — SALTADA (--reuse)"
else
step "FASE 0 — Descarga y registro de imágenes base"

descargar_si_falta() {
    local nombre=$1
    local vdi="$WSL/$nombre.vdi"
    local zip="$WSL/$nombre.vdi.zip"
    local ejemplo="$WSL/EJEMPLO_PRACTICA_11/$nombre.vdi"

    # 1) Si ya existe el .vdi y no está vacío, listo
    if [ -s "$vdi" ]; then
        log "$nombre.vdi ya existe, omitiendo descarga."
        return 0
    fi

    # 2) Si hay zip pero está vacío/inválido, lo borramos para re-descargar
    if [ -f "$zip" ]; then
        if ! unzip -tq "$zip" >/dev/null 2>&1; then
            log "$nombre.vdi.zip corrupto o vacío — borrando para re-descargar."
            rm -f "$zip"
        fi
    fi

    # 3) Descargar zip si todavía no lo tenemos
    if [ ! -f "$zip" ]; then
        log "Descargando $nombre.vdi.zip..."
        wget -q --show-progress "$URL_BASE/$nombre.vdi.zip" -O "$zip" || {
            log "FALLO descarga remota — intentando fallback local..."
            rm -f "$zip"
        }
    fi

    # 4) Si tenemos zip válido, descomprimir
    if [ -f "$zip" ] && unzip -tq "$zip" >/dev/null 2>&1; then
        log "Descomprimiendo $nombre.vdi.zip..."
        unzip -o -q -d "$WSL" "$zip"
        rm -f "$zip"
    fi

    # 5) FALLBACK: copiar desde EJEMPLO_PRACTICA_11/ si lo tenemos a mano
    if [ ! -s "$vdi" ] && [ -s "$ejemplo" ]; then
        log "Usando $nombre.vdi desde EJEMPLO_PRACTICA_11/ (fallback local)."
        cp -f "$ejemplo" "$vdi"
    fi

    # 6) Verificación final
    if [ ! -s "$vdi" ]; then
        echo "ERROR: no se ha podido obtener $nombre.vdi" >&2
        echo "       Coloca manualmente $nombre.vdi en $WSL/ y vuelve a lanzar." >&2
        exit 1
    fi
    log "$nombre.vdi listo ($(du -h "$vdi" | awk '{print $1}'))."
}

descargar_si_falta "base_cda"
descargar_si_falta "swap1GB"

log "Asegurando VM auxiliar moderna CDA_NO_BORRAR (Debian_64)..."
"$VBOX" unregistervm CDA_NO_BORRAR --delete >/dev/null 2>&1 || true
rm -rf "$WSL/CDA_NO_BORRAR" 2>/dev/null || true

"$VBOX" createvm --name CDA_NO_BORRAR --basefolder "$WIN" --register --ostype Debian_64 >/dev/null 2>&1
"$VBOX" storagectl CDA_NO_BORRAR --name SATA_AUX --add sata --portcount 2 >/dev/null 2>&1

registrar_imagen() {
    local img=$1 tipo=$2
    local vdi_win="$WIN\\$img.vdi"

    log "Registrando $img.vdi como $tipo..."
    "$VBOX" storageattach CDA_NO_BORRAR --storagectl SATA_AUX --port 0 --device 0 \
        --type hdd --medium none >/dev/null 2>&1 || true
    "$VBOX" closemedium disk "$vdi_win" >/dev/null 2>&1 || true
    # Renombrar UUID interno para evitar colisiones con discos previamente registrados
    "$VBOX" internalcommands sethduuid "$vdi_win" >/dev/null 2>&1 || true
    "$VBOX" storageattach CDA_NO_BORRAR --storagectl SATA_AUX --port 0 --device 0 \
        --type hdd --medium "$vdi_win" >/dev/null 2>&1 || true
    "$VBOX" storageattach CDA_NO_BORRAR --storagectl SATA_AUX --port 0 --device 0 \
        --type hdd --medium none >/dev/null 2>&1 || true
    "$VBOX" modifymedium "$vdi_win" --type "$tipo" >/dev/null 2>&1 || true

    log "  $img.vdi → tipo $tipo OK"
}

registrar_imagen "base_cda" "multiattach"
registrar_imagen "swap1GB"   "immutable"
fi  # fin bloque REUSE FASE 0

# =============================================================================
# FASE 1 — Creación de máquinas virtuales (solo en modo normal)
# =============================================================================
if [ "$REUSE" = "1" ]; then
    step "FASE 1 — SALTADA (--reuse)"
else
step "FASE 1 — Aprovisionamiento de VMs"

# CLIENTE (193.147.87.33 | vlan1 + NAT)
MV="CLIENTE_$ID"
if ! vm_existe "$MV"; then
    log "Creando $MV..."
    crear_vm_base "$MV"
    "$VBOX" modifyvm "$MV" \
        --nic1 intnet --intnet1 vlan1 \
        --nic2 nat --natpf2 "ssh,tcp,,$P_CLIENTE,,22" >/dev/null
    prop "$MV" /DSBOX/num_interfaces     2
    prop "$MV" /DSBOX/eth/0/type         static
    prop "$MV" /DSBOX/eth/0/address      193.147.87.33
    prop "$MV" /DSBOX/eth/0/netmask      24
    prop "$MV" /DSBOX/eth/1/type         dhcp
    prop "$MV" /DSBOX/default_gateway    193.147.87.1
    prop "$MV" /DSBOX/default_nameserver 8.8.8.8
    prop "$MV" /DSBOX/host_name          cliente
fi

# BALANCEADOR (193.147.87.47 + 10.10.10.1 | vlan1 + vlan2 + NAT)
MV="BALANCEADOR_$ID"
if ! vm_existe "$MV"; then
    log "Creando $MV..."
    crear_vm_base "$MV"
    "$VBOX" modifyvm "$MV" \
        --nic1 intnet --intnet1 vlan1 \
        --nic2 intnet --intnet2 vlan2 \
        --nic3 nat --natpf3 "ssh,tcp,,$P_BALANCEADOR,,22" >/dev/null
    prop "$MV" /DSBOX/num_interfaces     3
    prop "$MV" /DSBOX/eth/0/type         static
    prop "$MV" /DSBOX/eth/0/address      193.147.87.47
    prop "$MV" /DSBOX/eth/0/netmask      24
    prop "$MV" /DSBOX/eth/1/type         static
    prop "$MV" /DSBOX/eth/1/address      10.10.10.1
    prop "$MV" /DSBOX/eth/1/netmask      24
    prop "$MV" /DSBOX/eth/2/type         dhcp
    prop "$MV" /DSBOX/default_gateway    193.147.87.1
    prop "$MV" /DSBOX/default_nameserver 8.8.8.8
    prop "$MV" /DSBOX/host_name          balanceador
fi

# APACHE1 (10.10.10.11 | vlan2 + NAT)
MV="APACHE1_$ID"
if ! vm_existe "$MV"; then
    log "Creando $MV..."
    crear_vm_base "$MV"
    "$VBOX" modifyvm "$MV" \
        --nic1 intnet --intnet1 vlan2 \
        --nic2 nat --natpf2 "ssh,tcp,,$P_APACHE1,,22" >/dev/null
    prop "$MV" /DSBOX/num_interfaces     2
    prop "$MV" /DSBOX/eth/0/type         static
    prop "$MV" /DSBOX/eth/0/address      10.10.10.11
    prop "$MV" /DSBOX/eth/0/netmask      24
    prop "$MV" /DSBOX/eth/1/type         dhcp
    prop "$MV" /DSBOX/default_gateway    10.10.10.1
    prop "$MV" /DSBOX/default_nameserver 8.8.8.8
    prop "$MV" /DSBOX/host_name          apache1
fi

# APACHE2 (10.10.10.22 | vlan2 + NAT)
MV="APACHE2_$ID"
if ! vm_existe "$MV"; then
    log "Creando $MV..."
    crear_vm_base "$MV"
    "$VBOX" modifyvm "$MV" \
        --nic1 intnet --intnet1 vlan2 \
        --nic2 nat --natpf2 "ssh,tcp,,$P_APACHE2,,22" >/dev/null
    prop "$MV" /DSBOX/num_interfaces     2
    prop "$MV" /DSBOX/eth/0/type         static
    prop "$MV" /DSBOX/eth/0/address      10.10.10.22
    prop "$MV" /DSBOX/eth/0/netmask      24
    prop "$MV" /DSBOX/eth/1/type         dhcp
    prop "$MV" /DSBOX/default_gateway    10.10.10.1
    prop "$MV" /DSBOX/default_nameserver 8.8.8.8
    prop "$MV" /DSBOX/host_name          apache2
fi

# STORAGE (10.10.10.33 | vlan2 + NAT + 4 discos iSCSI)
MV="STORAGE_$ID"
if ! vm_existe "$MV"; then
    log "Creando $MV (portcount=6 para 4 discos RAID)..."
    crear_vm_base "$MV" 6
    "$VBOX" modifyvm "$MV" \
        --nic1 intnet --intnet1 vlan2 \
        --nic2 nat --natpf2 "ssh,tcp,,$P_STORAGE,,22" >/dev/null
    prop "$MV" /DSBOX/num_interfaces     2
    prop "$MV" /DSBOX/eth/0/type         static
    prop "$MV" /DSBOX/eth/0/address      10.10.10.33
    prop "$MV" /DSBOX/eth/0/netmask      24
    prop "$MV" /DSBOX/eth/1/type         dhcp
    prop "$MV" /DSBOX/default_gateway    10.10.10.1
    prop "$MV" /DSBOX/default_nameserver 8.8.8.8
    prop "$MV" /DSBOX/host_name          storage

    # 4 discos VDI de 100 MB para el RAID5 (puertos 2-5 del controlador SATA)
    for i in 1 2 3 4; do
        local_vdi="$WSL/ISCSI${i}_$MV.vdi"
        win_vdi="$WIN\\ISCSI${i}_$MV.vdi"
        if [ ! -f "$local_vdi" ]; then
            log "  Creando disco RAID ISCSI${i} (100 MB)..."
            "$VBOX" createhd --filename "$win_vdi" --size 100 --format VDI >/dev/null
        fi
        "$VBOX" storageattach "$MV" --storagectl "SATA_$MV" \
            --port $((i+1)) --device 0 --type hdd --medium "$win_vdi" >/dev/null
    done
fi
fi  # fin bloque REUSE FASE 1

# =============================================================================
# FASE 2 — Arranque de VMs en headless (inteligente: solo las que no corren)
# =============================================================================
step "FASE 2 — Arrancando VMs en modo headless"
for mv in "CLIENTE_$ID" "BALANCEADOR_$ID" "APACHE1_$ID" "APACHE2_$ID" "STORAGE_$ID"; do
    if vm_corriendo "$mv"; then
        log "  ↷ $mv ya está en Running — se mantiene"
    else
        log "Iniciando $mv..."
        "$VBOX" startvm "$mv" --type headless 2>/dev/null \
            || log "  (error al iniciar $mv — puede que ya esté arrancando)"
    fi
done

# =============================================================================
# FASE 3 — Configuración remota vía SSH (orden estricto de dependencias)
# =============================================================================
step "FASE 3 — Esperando disponibilidad SSH"

# Esperar SSH en paralelo: las 4 VMs arrancan a la vez, no tiene sentido
# esperar STORAGE, luego APACHE1, etc. — esperamos todas simultáneamente.
_ssh_pids=()
_tmp_ssh=$(mktemp -d)

for _par in "${P_STORAGE}:STORAGE" "${P_APACHE1}:APACHE1" \
            "${P_APACHE2}:APACHE2" "${P_BALANCEADOR}:BALANCEADOR"; do
    _p=${_par%%:*}; _m=${_par##*:}
    ( esperar_ssh "$_p" "$_m" > "$_tmp_ssh/$_m.log" 2>&1
      echo $? > "$_tmp_ssh/$_m.exit" ) &
    _ssh_pids+=($!)
done

# Mostrar progreso mientras esperamos
echo "    Esperando SSH en las 4 VMs simultáneamente..."
while true; do
    _listas=0
    for _par in "${P_STORAGE}:STORAGE" "${P_APACHE1}:APACHE1" \
                "${P_APACHE2}:APACHE2" "${P_BALANCEADOR}:BALANCEADOR"; do
        _m=${_par##*:}
        [ -f "$_tmp_ssh/$_m.exit" ] && _listas=$((_listas+1))
    done
    printf "\r    [%d/4 VMs listas]" "$_listas"
    [ "$_listas" -eq 4 ] && break
    sleep 3
done
echo ""

# Comprobar errores y mostrar logs
_ssh_ok=1
for _par in "${P_STORAGE}:STORAGE" "${P_APACHE1}:APACHE1" \
            "${P_APACHE2}:APACHE2" "${P_BALANCEADOR}:BALANCEADOR"; do
    _m=${_par##*:}
    cat "$_tmp_ssh/$_m.log"
    _exit=$(cat "$_tmp_ssh/$_m.exit" 2>/dev/null || echo 1)
    [ "$_exit" = "0" ] || { echo "ERROR: SSH falló en $_m"; _ssh_ok=0; }
done
wait "${_ssh_pids[@]}" 2>/dev/null || true
rm -rf "$_tmp_ssh"
[ "$_ssh_ok" = "1" ] || exit 1

step "FASE 3 — Desplegando configuraciones internas"

# 1) STORAGE: RAID5 + iSCSI Target
log "[1/6] STORAGE → RAID5 + iSCSI Target"
ejecutar_en "$P_STORAGE" "$WSL/scripts/discos.sh"

# 2 y 3) APACHE1 y APACHE2: iSCSI initiator + o2cb (sin montar todavía)
log "[2/6] APACHE1 → iSCSI Initiator + OCFS2 pre-config"
ejecutar_en "$P_APACHE1" "$WSL/scripts/initiator.sh" 1

log "[3/6] APACHE2 → iSCSI Initiator + OCFS2 pre-config"
ejecutar_en "$P_APACHE2" "$WSL/scripts/initiator.sh" 2

# 4) APACHE1: formateo OCFS2 + montaje + index.php + monitor.php + Apache
log "[4/6] APACHE1 → mkfs OCFS2 + montaje + Apache + index.php + monitor.php"
sshpass -p "$VM_PASS" scp -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -q \
    -P "$P_APACHE1" "$WSL/web/monitor.php" "$VM_USER@$HOST_IP:/tmp/monitor.php"
ejecutar_en "$P_APACHE1" "$WSL/scripts/apache.sh"

# 5) APACHE2: solo monta y configura Apache (no formatea)
log "[5/6] APACHE2 → Montaje OCFS2 + Apache"
ejecutar_en "$P_APACHE2" "$WSL/scripts/apache2.sh"

# 6) BALANCEADOR: NGINX upstream round-robin
log "[6/6] BALANCEADOR → NGINX proxy inverso"
ejecutar_en "$P_BALANCEADOR" "$WSL/scripts/balanceador.sh"

# =============================================================================
# VERIFICACIÓN FINAL: 6 curl desde CLIENTE
# =============================================================================
step "VERIFICACIÓN — Prueba de balanceo desde CLIENTE (curl interno)"

echo ">>> Comprobando 6 peticiones desde CLIENTE → BALANCEADOR (round-robin)..."
declare -A hits=()
for i in 1 2 3 4 5 6; do
    result=$(sshpass -p "$VM_PASS" ssh \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -q \
        -p "$P_CLIENTE" "$VM_USER@$HOST_IP" \
        "curl -s --max-time 5 http://193.147.87.47/" 2>/dev/null || echo "sin respuesta")
    echo "  [$i] $result"
    ip=$(echo "$result" | grep -oP '10\.10\.10\.\d+' | head -1 || true)
    [ -n "$ip" ] && hits[$ip]=$(( ${hits[$ip]:-0} + 1 ))
done

echo
echo "  Resumen de distribución:"
for ip in "${!hits[@]}"; do
    echo "    $ip → ${hits[$ip]} petición(es)"
done

# =============================================================================
# APERTURA AUTOMÁTICA: VirtualBox Manager + Monitor PHP en el navegador
# =============================================================================
step "ABRIENDO ENTORNO DE DEMOSTRACIÓN"

abrir_url() {
    local url="$1"
    cmd.exe /c start "$url" 2>/dev/null \
    || explorer.exe "$url" 2>/dev/null \
    || powershell.exe -NoProfile -Command "Start-Process '$url'" 2>/dev/null \
    || echo "    Aviso: no se pudo abrir $url automáticamente."
}

echo ">>> [1/3] Abriendo VirtualBox Manager (5 VMs en Running)..."
cmd.exe /c start "" "C:\\Program Files\\Oracle\\VirtualBox\\VirtualBox.exe" 2>/dev/null \
    || powershell.exe -NoProfile -Command \
       "Start-Process 'C:\Program Files\Oracle\VirtualBox\VirtualBox.exe'" 2>/dev/null \
    || echo "    Aviso: no se pudo abrir VirtualBox Manager automáticamente."
sleep 2

echo ">>> [2/3] Abriendo túneles SSH: :8080→BALANCEADOR, :8081→APACHE1, :8082→APACHE2..."
sshpass -p "$VM_PASS" ssh \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
    -o ExitOnForwardFailure=yes \
    -q -N \
    -p "$P_BALANCEADOR" \
    -L 8080:localhost:80 \
    -L 8081:10.10.10.11:80 \
    -L 8082:10.10.10.22:80 \
    "$VM_USER@$HOST_IP" &
TUNNEL_PID=$!
sleep 3

echo ">>> [3/3] Abriendo monitor PHP en el navegador..."
abrir_url "http://localhost:8080/monitor.php"

echo
echo "=========================================================================="
echo "  INFRAESTRUCTURA DESPLEGADA Y DEMOSTRACIÓN ACTIVA"
echo
echo "  VirtualBox Manager  ->  5 VMs en estado Running"
echo "  Monitor de balanceo ->  http://localhost:8080/monitor.php"
echo "  Web principal       ->  http://localhost:8080/"
echo "  APACHE1 directo     ->  http://localhost:8081/"
echo "  APACHE2 directo     ->  http://localhost:8082/"
echo
echo "  Pulsa Ctrl+C para cerrar los tuneles y terminar."
echo "=========================================================================="

trap 'echo; echo ">>> Cerrando tunel SSH..."; kill "$TUNNEL_PID" 2>/dev/null; exit 0' INT TERM
wait "$TUNNEL_PID"
