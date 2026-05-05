#!/bin/bash
# =============================================================================
# balanceador.sh — NGINX: Proxy inverso con upstream Round-Robin
# Reparte por igual entre APACHE1 (10.10.10.11) y APACHE2 (10.10.10.22).
# =============================================================================
set -euo pipefail

echo ">>> [balanceador] Instalando NGINX..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq nginx

echo ">>> [balanceador] Eliminando configuración por defecto..."
rm -f /etc/nginx/sites-enabled/default

echo ">>> [balanceador] Creando /etc/nginx/conf.d/balanceo_cda.conf..."
cat > /etc/nginx/conf.d/balanceo_cda.conf << 'NGINXCONF'
upstream backend_cda {
    # Round-Robin implícito (algoritmo por defecto de NGINX)
    server 10.10.10.11:80 max_fails=2 fail_timeout=10s;
    server 10.10.10.22:80 max_fails=2 fail_timeout=10s;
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
        proxy_connect_timeout 5s;
        proxy_read_timeout    10s;
        # Si un upstream falla, NGINX reintenta automáticamente con el otro
        proxy_next_upstream error timeout http_502 http_503 http_504;
    }
}
NGINXCONF

echo ">>> [balanceador] Validando sintaxis (nginx -t)..."
nginx -t

echo ">>> [balanceador] Habilitando y reiniciando NGINX..."
systemctl enable nginx
systemctl restart nginx

echo ">>> [balanceador] Estado del servicio:"
systemctl is-active nginx && echo "    NGINX activo y en escucha en :80"

echo ">>> [balanceador] Configuración completada con éxito."
