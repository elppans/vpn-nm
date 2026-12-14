#!/usr/bin/env bash
# Exporta as conexões VPN (plugins e WireGuard) do NetworkManager
# e copia os certificados/chaves que elas referenciam.
#
# Funciona com keyfiles em /etc/NetworkManager/system-connections e também
# com conexões gerenciadas pelo netplan (Ubuntu 23.10+), cujos keyfiles são
# gerados em /run/NetworkManager/system-connections.
#
# Uso: ./exportar-vpn-nm.sh [diretório_destino]

set -euo pipefail

DEST="${1:-/Zanthus/Tools/networkmanager-vpn/networkmanager-import}"

# Precisa de root para ler os keyfiles e certificados de outros usuários
[[ $EUID -eq 0 ]] || exec sudo "$0" "$@"
OWNER="${SUDO_USER:-root}"

mkdir -p "$DEST/certs"
MAP="$DEST/certs.map"
printf 'conexao\tchave\tcaminho_original\tcopia\n' > "$MAP"

total=0; certs=0; faltando=0; semarquivo=0

# Pergunta ao próprio NetworkManager quais são as VPNs e onde está cada arquivo
# (FILENAME só existe no modo lista do nmcli, não em "connection show <uuid>")
while IFS=: read -r uuid tipo origem; do
    [[ "$tipo" == "vpn" || "$tipo" == "wireguard" ]] || continue

    origem=${origem//\\:/:}
    nome=$(nmcli -g connection.id connection show "$uuid")

    # Nome de arquivo seguro a partir do nome da conexão
    name=$(printf '%s' "$nome" | tr '/\\:*?"<>| ' '__________')
    conn="$name.nmconnection"

    echo "Conexão: $nome"
    if [[ -z "$origem" || ! -f "$origem" ]]; then
        echo "  [ERRO] arquivo da conexão não encontrado (${origem:-sem FILENAME})"
        semarquivo=$((semarquivo + 1))
        continue
    fi
    echo "  origem: $origem"

    cp -p "$origem" "$DEST/$conn"
    total=$((total + 1))

    # Qualquer chave cujo valor seja um caminho absoluto (com ou sem file://)
    while IFS='=' read -r k v; do
        p="${v#file://}"
        if [[ -f "$p" ]]; then
            mkdir -p "$DEST/certs/$name"
            cp -p "$p" "$DEST/certs/$name/"
            printf '%s\t%s\t%s\t%s\n' "$conn" "$k" "$p" "certs/$name/$(basename "$p")" >> "$MAP"
            echo "  [ok]       $k -> $p"
            certs=$((certs + 1))
        elif [[ "$p" =~ \.(crt|pem|key|cer|p12|pfx|der|ovpn)$ ]]; then
            echo "  [FALTANDO] $k -> $p"
            faltando=$((faltando + 1))
        fi
    done < <(grep -E '^[A-Za-z0-9._-]+=(file://)?/' "$origem" || true)
done < <(nmcli -t -f UUID,TYPE,FILENAME connection show)

chown -R "$OWNER": "$DEST"
find "$DEST" -type d -exec chmod 700 {} +
find "$DEST" -type f ! -name '*.sh' -exec chmod 600 {} +

echo
echo "Conexões exportadas: $total"
echo "Arquivos copiados:   $certs"
echo "Arquivos ausentes:   $faltando"
echo "Sem arquivo:         $semarquivo"
echo "Destino:             $DEST"
echo "Mapa de caminhos:    $MAP"