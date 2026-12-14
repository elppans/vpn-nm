#!/usr/bin/env bash
# Importa as conexões VPN exportadas pelo exportar-vpn-nm.sh:
# instala os keyfiles, copia os certificados e ajusta os caminhos.
#
# Uso: ./importar-vpn-nm.sh [-n] [-f] [-c dir_certs] [diretório_origem]
#   -n  simulação: mostra o que faria sem alterar nada
#   -f  substitui conexões que já existem (mesmo UUID), com backup
#   -c  onde instalar os certificados (padrão: /etc/NetworkManager/certs)

set -euo pipefail

[[ $EUID -eq 0 ]] || exec sudo "$0" "$@"

usage() { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

DRY=0; FORCE=0; CERT_BASE=/etc/NetworkManager/certs
while getopts "nfc:h" o; do
    case $o in
        n) DRY=1 ;;
        f) FORCE=1 ;;
        c) CERT_BASE=$OPTARG ;;
        *) usage ;;
    esac
done
shift $((OPTIND - 1))

SRC="${1:-/Zanthus/Tools/networkmanager-vpn/networkmanager-import}"
NM_DIR=/etc/NetworkManager/system-connections
MAP="$SRC/certs.map"
BACKUP="/var/backups/nm-vpn-import-$(date +%F-%H%M%S)"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

[[ -d "$SRC" ]] || { echo "Diretório não encontrado: $SRC"; exit 1; }
[[ -f "$MAP" ]] || echo "Aviso: $MAP não encontrado, os certificados não serão restaurados."

run() { if ((DRY)); then echo "    (simulação) $*"; else "$@"; fi; }

# Troca o caminho de uma chave no keyfile, preservando o prefixo file://
troca_caminho() {
    local arq=$1 chave=$2 antigo=$3 novo=$4
    awk -v k="$chave" -v old="$antigo" -v new="$novo" '
    {
        i = index($0, "=")
        if (i > 0) {
            kk = substr($0, 1, i - 1); vv = substr($0, i + 1); pre = ""
            if (substr(vv, 1, 7) == "file://") { pre = "file://"; vv = substr(vv, 8) }
            if (kk == k && vv == old) { print kk "=" pre new; next }
        }
        print
    }' "$arq" > "$arq.tmp" && mv "$arq.tmp" "$arq"
}

shopt -s nullglob
files=("$SRC"/*.nmconnection)
((${#files[@]})) || { echo "Nenhum .nmconnection em $SRC"; exit 1; }
((DRY)) && echo "=== MODO SIMULAÇÃO: nada será alterado ==="

importadas=0; puladas=0; certs=0; avisos=0

for f in "${files[@]}"; do
    conn=$(basename "$f")
    name="${conn%.nmconnection}"
    uuid=$(grep -m1 '^uuid=' "$f" | cut -d= -f2 || true)
    echo "Conexão: $conn"

    # Conexão já existe neste sistema?
    if [[ -n "$uuid" ]] && nmcli -t -f UUID connection show | grep -x "$uuid" >/dev/null; then
        if ((FORCE)); then
            atual=$(nmcli -t -f UUID,FILENAME connection show | awk -F: -v u="$uuid" '$1==u{sub(/^[^:]*:/,""); print; exit}')
            echo "  já existe (UUID $uuid), será substituída"
            if [[ -n "$atual" && -f "$atual" ]]; then
                run mkdir -p "$BACKUP"
                run cp -p "$atual" "$BACKUP/"
                echo "  backup: $BACKUP/$(basename "$atual")"
            fi
            # nmcli remove tanto o keyfile quanto o YAML do netplan, se houver
            run nmcli connection delete "$uuid"
        else
            echo "  já existe (UUID $uuid), pulando (use -f para substituir)"
            puladas=$((puladas + 1))
            continue
        fi
    fi

    cp "$f" "$STAGE/$conn"

    # Restaura certificados e ajusta os caminhos no keyfile
    if [[ -f "$MAP" ]]; then
        while IFS=$'\t' read -r mconn chave orig copia; do
            [[ "$mconn" == "$conn" ]] || continue
            if [[ ! -f "$SRC/$copia" ]]; then
                echo "  [FALTANDO] $SRC/$copia"
                avisos=$((avisos + 1))
                continue
            fi
            novo="$CERT_BASE/$name/$(basename "$copia")"
            run install -D -m 600 -o root -g root "$SRC/$copia" "$novo"
            troca_caminho "$STAGE/$conn" "$chave" "$orig" "$novo"
            echo "  [ok] $chave: $orig -> $novo"
            certs=$((certs + 1))
        done < <(tail -n +2 "$MAP")
    fi

    # Caminhos que continuam apontando para arquivos inexistentes
    while IFS='=' read -r k v; do
        p="${v#file://}"
        [[ -f "$p" ]] && continue
        ((DRY)) && [[ "$p" == "$CERT_BASE"/* ]] && continue
        echo "  [AVISO] $k aponta para $p, que não existe"
        avisos=$((avisos + 1))
    done < <(grep -E '^[A-Za-z0-9._-]+=(file://)?/' "$STAGE/$conn" || true)

    # Usuários em permissions= que não existem nesta máquina
    perms=$(grep -m1 '^permissions=' "$STAGE/$conn" | cut -d= -f2- || true)
    for u in $(grep -oE 'user:[^:;]+' <<< "$perms" | cut -d: -f2); do
        if ! id "$u" &>/dev/null; then
            echo "  [AVISO] permissions= restringe ao usuário '$u', que não existe aqui"
            avisos=$((avisos + 1))
        fi
    done

    run install -m 600 -o root -g root "$STAGE/$conn" "$NM_DIR/$conn"
    importadas=$((importadas + 1))
done

if ((!DRY && importadas)); then
    nmcli connection reload
fi

echo
echo "Conexões importadas:  $importadas"
echo "Conexões puladas:     $puladas"
echo "Certificados:         $certs"
echo "Avisos:               $avisos"
((FORCE && !DRY)) && [[ -d "$BACKUP" ]] && echo "Backup das antigas:   $BACKUP"
echo
nmcli -t -f NAME,TYPE connection show | grep -E ':(vpn|wireguard)$' | cut -d: -f1 | sed 's/^/  VPN: /' || true