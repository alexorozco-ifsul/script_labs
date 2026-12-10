#!/bin/bash
# =============================================================================
# setupifsul.sh - Configuração das máquinas dos laboratórios do IFSul
# Alvo: Ubuntu 26.04 LTS (resolute), amd64
#
# Fluxo previsto:
#   1. Rodar este script UMA vez na máquina-template (faz os downloads pesados).
#   2. A TI clona a template para as máquinas do laboratório.
#   3. Em cada máquina, o laboratorista só liga e define o IP (conforme a posição
#      do PC). No primeiro boot, o serviço identidade-clone gera a identidade
#      própria da máquina e reinicia uma vez, sozinho. No boot seguinte, o serviço
#      nome-fog consulta o FOG pelo MAC e aplica o nome cadastrado lá.
#
# Rodar o script de novo numa máquina é opcional: serve para corrigir uma etapa
# que falhou ou aplicar mudanças novas deste repositório.
#
# Uso:   wget -qO setupifsul.sh https://raw.githubusercontent.com/alexorozco-ifsul/script_labs/main/setupifsul.sh
#        sudo bash setupifsul.sh
#
# Senha do administrador (ifsul) pelo arquivo ".env" (opcional, só na primeira
# execução): se existir um ".env" na mesma pasta do script com a linha
# ROOT_PASS=suasenha  o script aplica a senha ao usuário ifsul e, em seguida,
# APAGA o arquivo (com shred). Nas execuções seguintes a senha já definida no
# ifsul é mantida, sem perguntar e sem alterar. Sem o .env, a senha que o ifsul
# já tem (a definida na instalação do Ubuntu) é mantida; o script só pergunta a
# senha no terminal se o ifsul estiver sem senha.
#
# O script pode ser executado novamente na mesma máquina: as etapas já concluídas
# (registradas em /var/lib/setupifsul/etapas ou marcadas "[OK]" no log de uma
# execução anterior) são PULADAS; só roda o que falhou ou é novo. Para refazer:
#   sudo bash setupifsul.sh --refazer              (todas as etapas)
#   sudo bash setupifsul.sh --refazer python_ia    (só as etapas citadas)
#   sudo bash setupifsul.sh --ajuda                (lista os nomes das etapas)
# Uma etapa que falha não interrompe as outras; no final é mostrado um resumo com
# as falhas. Log completo em /var/log/setupifsul.log
# =============================================================================

set -uo pipefail

# ----------------------------------------------------------------------------
# Opções: --refazer [etapa...]  e  --ajuda
# ----------------------------------------------------------------------------
REFAZER=()
AJUDA=""
while [ $# -gt 0 ]; do
    case $1 in
        --refazer)
            shift
            while [ $# -gt 0 ] && [[ $1 != -* ]]; do REFAZER+=("$1"); shift; done
            [ ${#REFAZER[@]} -gt 0 ] || REFAZER=(todas)
            ;;
        -h|--ajuda|--help) AJUDA=1; shift ;;
        *) echo "Opção desconhecida: $1 (use --ajuda)"; exit 1 ;;
    esac
done

# Etapas, lidas das linhas "passo" do fim deste arquivo: "função|descrição|sempre"
lista_etapas() {
    sed -nE 's/^passo (--sempre )?"([^"]*)" +([a-z_]+)$/\3|\2|\1/p' "${BASH_SOURCE[0]}"
}
if [ -n "$AJUDA" ]; then
    cat <<'EOT'
Uso: sudo bash setupifsul.sh [--refazer [etapa...]]

Sem opções, roda só as etapas que ainda não foram concluídas nesta máquina.
  --refazer            refaz todas as etapas
  --refazer etapa...   refaz só as etapas citadas (nomes abaixo)

Etapas (* = verifica sozinha o que falta e roda em toda execução):
EOT
    lista_etapas | while IFS='|' read -r f d sempre; do
        # Troca $ADMIN, $ALUNO e ${SWAP_GB} pelos valores da seção Configurações
        for v in ADMIN ALUNO SWAP_GB; do
            val=$(sed -nE "s/^$v=\"?([^\" ]*)\"?.*/\1/p" "${BASH_SOURCE[0]}" | head -n 1)
            d=${d//"\${$v}"/$val}; d=${d//"\$$v"/$val}
        done
        printf '  %-24s %s%s\n' "$f" "$d" "${sempre:+ *}"
    done
    echo
    echo "Ao refazer usuario_aluno, refaça também home_limpa (que guarda o modelo da home)."
    exit 0
fi
for r in "${REFAZER[@]}"; do
    [ "$r" = todas ] && continue
    lista_etapas | cut -d'|' -f1 | grep -Fxq -- "$r" ||
        { echo "Etapa desconhecida: $r (veja os nomes com --ajuda)"; exit 1; }
done

# ----------------------------------------------------------------------------
# Root e arquivo .env (opcional)
# ----------------------------------------------------------------------------
if [ "$EUID" -ne 0 ]; then
    echo "Execute como root: sudo bash $0"
    exit 1
fi

# Senha do administrador vinda de um .env ao lado do script (ou de ROOT_PASS no ambiente).
# O arquivo NÃO é executado: só a linha ROOT_PASS=... é lida, como texto (aspas
# simples ou duplas em volta são opcionais). Como guarda uma senha, o script o deixa
# com dono root e permissão 600 antes de ler. A remoção acontece em senha_root(),
# depois que a senha foi aplicada.
ROOT_PASS="${ROOT_PASS:-}"
ENV_USADO=""
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)
ENV_FILE="${ENV_FILE:-${SCRIPT_DIR:+$SCRIPT_DIR/.env}}"
if [ -z "$ROOT_PASS" ] && [ -n "$ENV_FILE" ] && [ -f "$ENV_FILE" ]; then
    if [ "$(stat -c '%U:%a' "$ENV_FILE")" != "root:600" ]; then
        printf '\033[1;33m[AVISO]\033[0m Ajustando %s para dono root e permissão 600 (só o root lê).\n' "$ENV_FILE"
        chown root:root "$ENV_FILE" && chmod 600 "$ENV_FILE" || {
            echo "Não foi possível proteger $ENV_FILE; abortando."; exit 1; }
    fi
    ROOT_PASS=$(sed -n 's/^ROOT_PASS=//p' "$ENV_FILE" | head -n 1 | tr -d '\r')
    ROOT_PASS=${ROOT_PASS#[\"\']}; ROOT_PASS=${ROOT_PASS%[\"\']}
    if [ -n "$ROOT_PASS" ]; then
        ENV_USADO=$ENV_FILE
        echo "Senha do administrador lida de $ENV_FILE (o arquivo será apagado após aplicá-la)."
    else
        echo "Aviso: $ENV_FILE não tem a linha ROOT_PASS=...; arquivo ignorado."
    fi
fi

# ----------------------------------------------------------------------------
# Configurações
# ----------------------------------------------------------------------------
REPO="https://raw.githubusercontent.com/alexorozco-ifsul/script_labs/main"
ALUNO="alunoinfo"                 # usuário dos alunos (home limpa a cada sessão)
ADMIN="ifsul"                     # usuário administrador (escondido da tela de login)
SWAP_GB=20                        # tamanho do /swapfile adicional
FOG_SERVER="172.16.0.50"          # servidor FOG que informa o nome da máquina pelo MAC

PT_URL="https://www.dropbox.com/scl/fi/4yn88h3o8ihbiodj3twme/CiscoPacketTracer_901_Ubuntu_64bit.deb?rlkey=p80dod2n2jg2mgq74sgstg0vt&st=tuehpkz6&dl=1"
PT_SHA256="3683dd87e779885372ae9a35c1a6e594d12f493e649e7c697408729c1459479b"

# Versões: só o Packet Tracer (arquivo fixo) é fixo. O resto é instalado na versão
# mais nova disponível quando a etapa roda.

# Spring Tools: o link da versão atual é lido da página oficial
STS_PAGINA="https://spring.io/tools"

BRMODELO_URL="https://github.com/chcandido/brModelo/releases/latest/download/brModelo.jar"
BRMODELO_ICON="https://github.com/chcandido/brModelo/raw/master/src/imagens/icone.png"

# update-notifier (avisos de atualização) e não update-manager: o update-manager é
# dependência do ubuntu-desktop-minimal, e removê-lo derruba o metapacote do desktop
APT_REMOVER=(gnome-initial-setup totem showtime update-notifier apport apport-gtk)

APT_INSTALAR=(
    default-jdk uidmap libreoffice virtualbox vlc git curl wget rsync
    net-tools traceroute nmap openssh-server
    mysql-server apache2 php libapache2-mod-php php-mysql
    python3-pip python3-venv
)

# "nome|opções[|trilha]" - instalados em segundo plano, em paralelo com o resto.
# "trilha": usa a trilha numérica mais nova com versão estável (ex.: node 26/stable),
# para snaps cujo canal latest está vazio ou parado numa versão antiga.
SNAPS=(
    "eclipse|--classic"
    "node|--classic|trilha"                     # canal latest do snap node está vazio
    "android-studio|--classic"
    "code|--classic"
    "sublime-text|--classic"
    "mysql-workbench-community|"
    "arduino||trilha"                           # latest ainda é a IDE 1.8.19
    "postman|"
    "blender|--classic"
    "blockbench-snapcraft|"
    "intellij-idea-community|--classic"
)

# Bibliotecas de ciência de dados e IA do python3 dos usuários (ambiente /opt/ia)
IA_PACOTES=(scikit-learn matplotlib pandas seaborn tensorflow ipykernel)

# ----------------------------------------------------------------------------
# Infraestrutura
# ----------------------------------------------------------------------------
LOG=/var/log/setupifsul.log
SNAP_LOG=/var/log/setupifsul-snaps.log
FALHAS=()
TMP=""

msg()  { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
aviso(){ printf '\033[1;33m[AVISO]\033[0m %s\n' "$*"; }

ESTADO_ETAPAS=/var/lib/setupifsul/etapas    # descrições das etapas concluídas

# A etapa já foi concluída nesta máquina?  Vale o registro em $ESTADO_ETAPAS ou, em
# máquinas onde uma versão anterior do script rodou (antes deste registro existir),
# a linha "[OK] descrição" no log. A descrição identifica a etapa: quando o que uma
# etapa faz muda, muda-se a descrição, e ela roda de novo uma vez.
etapa_feita() {
    grep -Fxqs -- "$1" "$ESTADO_ETAPAS" && return 0
    if grep -Fxqs -- "[OK] $1" "$LOG"; then registra_etapa "$1"; return 0; fi
    return 1
}
registra_etapa() {
    mkdir -p "$(dirname "$ESTADO_ETAPAS")"
    grep -Fxqs -- "$1" "$ESTADO_ETAPAS" || echo "$1" >> "$ESTADO_ETAPAS"
}
refazer() {
    local r
    for r in "${REFAZER[@]}"; do [ "$r" = todas ] || [ "$r" = "$1" ] && return 0; done
    return 1
}

# passo [--sempre] "descrição" função [args...]  -> executa, registra e segue em frente
# Sem --sempre: pula se a etapa já foi concluída. Com --sempre: a etapa roda em toda
# execução porque ela mesma verifica o que falta (e só faz isso).
passo() {
    local sempre=""
    [ "$1" = "--sempre" ] && { sempre=1; shift; }
    local desc=$1; shift
    local func=$1
    msg "$desc"
    if [ -z "$sempre" ] && ! refazer "$func" && etapa_feita "$desc"; then
        echo "[PULADA] $desc (já concluída; para refazer: --refazer $func)"
        return 0
    fi
    if "$@"; then
        echo "[OK] $desc"
        [ -n "$sempre" ] || registra_etapa "$desc"
    else
        echo "[FALHA] $desc"
        FALHAS+=("$desc")
    fi
}

# baixa <url> <destino>  (com novas tentativas)
baixa() {
    wget -q --tries=5 --waitretry=5 --timeout=60 "$1" -O "$2.part" && mv "$2.part" "$2"
}

# baixa um arquivo deste repositório
baixa_repo() { baixa "$REPO/$1" "$2"; }

apt_get() {
    DEBIAN_FRONTEND=noninteractive apt-get -y \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
        -o DPkg::Lock::Timeout=600 "$@"
}

# apt-get update esperando a trava das listas (o DPkg::Lock::Timeout só cobre a do
# dpkg; a atualização automática do Ubuntu pode estar com as listas ocupadas)
apt_update() {
    local i
    for i in $(seq 60); do
        apt_get update && return 0
        sleep 10
    done
    return 1
}

como_aluno() { runuser -u "$ALUNO" -- "$@"; }

# saida_contem <padrão> comando [args...]  -> o comando escreve o texto procurado?
# Não usar "comando | grep -q": com pipefail, o grep -q fecha o pipe ao achar o
# texto, o comando recebe SIGPIPE e o teste "falha" mesmo tendo encontrado.
saida_contem() {
    local padrao=$1 saida; shift
    saida=$("$@" 2>/dev/null)
    grep -q -- "$padrao" <<< "$saida"
}

# ----------------------------------------------------------------------------
# Verificações iniciais
# ----------------------------------------------------------------------------
. /etc/os-release
if [ "${VERSION_ID:-}" != "26.04" ]; then
    aviso "Este script foi feito para o Ubuntu 26.04 (detectado: ${PRETTY_NAME:-desconhecido})."
    read -r -p "Continuar mesmo assim? [s/N] " r
    [[ "$r" =~ ^[sS]$ ]] || exit 1
fi

if ! wget -q --spider --timeout=15 "$REPO/setupifsul.sh"; then
    echo "Sem acesso a $REPO - verifique a rede."
    exit 1
fi

# Senha do administrador ($ADMIN = ifsul): definida uma única vez, na template.
# Nos clones ela já existe e o script não pergunta.
# Para trocar depois: sudo passwd ifsul
admin_tem_senha() { [[ "$(getent shadow "$ADMIN" | cut -d: -f2)" == \$* ]]; }
if [ -z "${ROOT_PASS:-}" ] && ! admin_tem_senha; then
    echo "O usuário $ADMIN ainda não tem senha (primeira execução, na template)."
    while true; do
        read -r -s -p "Nova senha para $ADMIN: " ROOT_PASS; echo
        read -r -s -p "Repita a senha: " r; echo
        [ -n "$ROOT_PASS" ] && [ "$ROOT_PASS" = "$r" ] && break
        echo "As senhas não conferem ou estão vazias. Tente de novo."
    done
fi

exec > >(tee -a "$LOG") 2>&1
echo "===== setupifsul.sh - início: $(date) ====="

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# ----------------------------------------------------------------------------
# Etapas
# ----------------------------------------------------------------------------
senha_root() {
    if [ -z "${ROOT_PASS:-}" ]; then
        echo "Senha de $ADMIN já definida: mantida."
        return 0
    fi
    if ! id "$ADMIN" >/dev/null 2>&1; then
        echo "Erro: usuário $ADMIN não existe no sistema."
        return 1
    fi
    echo "$ADMIN:$ROOT_PASS" | chpasswd || return 1
    # Senha aplicada: o .env (senha em texto puro) não é mais necessário
    if [ -n "$ENV_USADO" ] && [ -f "$ENV_USADO" ]; then
        shred -u "$ENV_USADO" 2>/dev/null || rm -f "$ENV_USADO"
        [ ! -e "$ENV_USADO" ] && echo "Arquivo $ENV_USADO apagado." ||
            aviso "Não foi possível apagar $ENV_USADO: apague-o manualmente."
    fi
    return 0
}

# Máquinas clonadas saem com a identidade da template (machine-id, chaves de host do
# SSH, chave do NetworkManager que gera os endereços IPv6, etc.). Em vez de exigir que
# o script rode em cada clone, instala um serviço que, no boot, compara o UUID do
# hardware (placa/VM) com o registrado: se mudou, é um clone -> gera identidade nova e
# reinicia uma vez. O nome da máquina vem do FOG (consulta pelo MAC, serviço
# nome-fog, feita depois do reboot, quando a rede já está ativa). O IP não é
# alterado: o laboratorista define conforme a posição do PC no laboratório.
identidade() {
    mkdir -p /var/lib/setupifsul
    cat > /usr/local/sbin/identidade-clone <<'EOT'
#!/bin/bash
# Gera identidade nova quando a máquina é um clone (UUID do hardware mudou).
# Uso: identidade-clone [--sem-reiniciar]
ESTADO=/var/lib/setupifsul/uuid
UUID=$(cat /sys/class/dmi/id/product_uuid 2>/dev/null || echo desconhecido)
[ "$(cat "$ESTADO" 2>/dev/null)" = "$UUID" ] && exit 0

echo "Hardware diferente do registrado ($UUID): gerando identidade nova."
# machine-id (aleatório; não usar systemd-machine-id-setup, que pode derivar do UUID)
systemd-id128 new > /etc/machine-id.novo && mv /etc/machine-id.novo /etc/machine-id
chmod 444 /etc/machine-id
ln -sf /etc/machine-id /var/lib/dbus/machine-id
# Chaves de host do SSH
rm -f /etc/ssh/ssh_host_*
ssh-keygen -A
# NetworkManager: chave secreta (endereços IPv6 estáveis) e concessões DHCP da template
rm -f /var/lib/NetworkManager/secret_key /var/lib/NetworkManager/*.lease
# Segredo e semente aleatória do systemd (recriados automaticamente)
rm -f /var/lib/systemd/credential.secret /var/lib/systemd/random-seed
# Clone: o nome da template não vale mais. A rede ainda não subiu neste ponto (este
# serviço roda antes do NetworkManager), então só marca que falta buscar o nome no
# FOG; o serviço nome-fog faz isso quando a rede estiver ativa.
touch /var/lib/setupifsul/nome-pendente

# Só reinicia se o registro foi gravado (senão reiniciaria em todo boot)
if ! { echo "$UUID" > "$ESTADO" && [ "$(cat "$ESTADO")" = "$UUID" ]; }; then
    logger -t identidade-clone "ERRO: não gravou $ESTADO; sem reiniciar"
    exit 1
fi
logger -t identidade-clone "Identidade nova gerada para o hardware $UUID"
# Reinicia uma vez para todos os serviços usarem a identidade nova
[ "${1:-}" = "--sem-reiniciar" ] || systemctl --no-block reboot
exit 0
EOT
    chmod 755 /usr/local/sbin/identidade-clone

    cat > /etc/systemd/system/identidade-clone.service <<'EOT'
[Unit]
Description=Gera identidade nova em máquinas clonadas (machine-id, SSH, rede)
After=local-fs.target
Before=NetworkManager.service ssh.service display-manager.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/identidade-clone

[Install]
WantedBy=multi-user.target
EOT
    # Nome da máquina via FOG (MAC -> hostname). Roda só enquanto existir o marcador
    # nome-pendente e tenta 30 vezes: ~2,5 min, ou até ~7,5 min se o FOG não responder
    # (10 s de espera de conexão por tentativa). Roda em segundo plano, sem atrasar o
    # boot. Se não achar, tenta de novo no próximo boot. Ao aplicar o nome, apaga o marcador.
    cat > /usr/local/sbin/nome-fog <<EOT
#!/bin/bash
FOG_SERVER="$FOG_SERVER"
EOT
    cat >> /usr/local/sbin/nome-fog <<'EOT'
# Consulta o FOG pelo MAC e aplica o hostname cadastrado (resposta "#!ok=NOME").
# Uso: nome-fog [--forcar] [tentativas]   (5 s entre tentativas; padrão 30)
#   Sem --forcar só age se existir o marcador nome-pendente (criado nos clones).
#   Com --forcar consulta o FOG mesmo sem o marcador (execução manual do setup).
PENDENTE=/var/lib/setupifsul/nome-pendente
FORCAR=""
[ "${1:-}" = "--forcar" ] && { FORCAR=1; shift; }
TENTATIVAS=${1:-30}
[ -f "$PENDENTE" ] || [ -n "$FORCAR" ] || exit 0
DIAG=""

# MACs das placas físicas (ignora lo, bridges, docker, VirtualBox etc.: não têm "device")
macs() {
    local d m
    for d in /sys/class/net/*; do
        [ -e "$d/device" ] || continue
        m=$(cat "$d/address" 2>/dev/null)
        [ -n "$m" ] && [ "$m" != "00:00:00:00:00:00" ] && echo "$m"
    done
}

for i in $(seq "$TENTATIVAS"); do
    for MAC in $(macs); do
        RESP=$(curl -fs --connect-timeout 10 "http://${FOG_SERVER}/fog/service/hostname.php?mac=${MAC}") || {
            DIAG="$MAC => sem resposta do FOG ($FOG_SERVER)"; continue; }
        DIAG="$MAC => resposta do FOG: ${RESP:0:120}"
        NOVO=$(sed -n 's/^#!ok=//p' <<< "$RESP" | head -n 1 | tr -d '\r[:space:]')
        # Nome válido (letras, números e hífen, até 63 caracteres) e diferente de "Null"
        [[ "$NOVO" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,62})$ ]] || continue
        [ "${NOVO,,}" != "null" ] || continue

        echo "FOG ($FOG_SERVER) devolveu o nome $NOVO para o MAC $MAC"
        hostnamectl set-hostname "$NOVO" || continue
        if grep -q '^127\.0\.1\.1' /etc/hosts; then
            sed -i "s/^127\.0\.1\.1.*/127.0.1.1    $NOVO/" /etc/hosts
        else
            echo "127.0.1.1    $NOVO" >> /etc/hosts
        fi
        rm -f "$PENDENTE"
        logger -t nome-fog "Hostname alterado para $NOVO (MAC $MAC)"
        exit 0
    done
    sleep 5
done
logger -t nome-fog "FOG não devolveu um nome válido. MACs: $(macs | tr '\n' ' ')| $DIAG"
echo "FOG não devolveu um nome válido. MACs testados: $(macs | tr '\n' ' ')"
echo "Última resposta: ${DIAG:-nenhuma (nenhuma placa de rede física encontrada?)}"
exit 1
EOT
    chmod 755 /usr/local/sbin/nome-fog

    cat > /etc/systemd/system/nome-fog.service <<'EOT'
[Unit]
Description=Define o nome da máquina consultando o FOG pelo MAC
After=network-online.target
Wants=network-online.target
ConditionPathExists=/var/lib/setupifsul/nome-pendente

[Service]
Type=simple
ExecStart=/usr/local/sbin/nome-fog
TimeoutStartSec=300

[Install]
WantedBy=multi-user.target
EOT
    systemctl daemon-reload &&
    systemctl enable identidade-clone.service nome-fog.service || return 1

    # Primeira execução (template): registra o hardware atual, sem trocar nada.
    # Se o script rodar num clone cujo serviço ainda não agiu, gera a identidade
    # agora (sem reiniciar; reinicie ao final).
    if [ ! -f /var/lib/setupifsul/uuid ]; then
        cat /sys/class/dmi/id/product_uuid > /var/lib/setupifsul/uuid 2>/dev/null ||
            echo desconhecido > /var/lib/setupifsul/uuid
        echo "Hardware desta máquina registrado como referência (template)."
    else
        /usr/local/sbin/identidade-clone --sem-reiniciar || return 1
    fi
    return 0
}

# Já com rede: busca o nome no FOG agora, em qualquer execução do setup (mesmo que a
# máquina não tenha sido detectada como clone). Se for clone e falhar, o marcador
# fica e o serviço nome-fog tenta de novo a cada boot.
nome_fog() {
    [ -x /usr/local/sbin/nome-fog ] || { aviso "nome-fog não instalado (etapa de identidade falhou?)"; return 1; }
    /usr/local/sbin/nome-fog --forcar 3 ||
        aviso "Nome não obtido do FOG (veja a mensagem acima). Confira se o MAC está cadastrado no FOG."
    return 0
}

# O instalador do Ubuntu grava /etc/netplan/00-installer-config.yaml com dhcp4: true.
# Quando o IP é definido à mão (GNOME/nmcli), o NetworkManager grava 90-NM-*.yaml, e o
# netplan JUNTA os dois: a conexão vira "automática + endereço fixo". Sem servidor DHCP,
# a placa cai no reboot ou quando o netplan é regenerado (ex.: atualização do netplan).
# Retira os arquivos do instalador/cloud-init (com backup); o NetworkManager passa a ser
# a única fonte: IP manual fica manual, e sem IP manual ele usa DHCP normalmente.
# Em clones, o arquivo do instalador ainda aponta para o MAC da máquina-template.
rede() {
    grep -qs 'renderer: NetworkManager' /etc/netplan/*.yaml || {
        echo "Netplan não usa o NetworkManager: configuração de rede não alterada."; return 0; }
    local bkp=/var/lib/setupifsul/netplan-backup f mudou=0
    mkdir -p "$bkp"
    for f in /etc/netplan/00-installer-config.yaml /etc/netplan/50-cloud-init.yaml; do
        [ -f "$f" ] || continue
        echo "Movendo $f para $bkp/"
        mv "$f" "$bkp/" && mudou=1
    done
    if [ -d /etc/cloud ]; then
        echo "network: {config: disabled}" > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
    fi
    # Nos laboratórios o IP vem do DHCP com filtro/reserva por MAC: garante que o
    # cliente DHCP se identifique pelo MAC (já é o padrão do NM; fica explícito para
    # não depender do machine-id, que muda nos clones)
    cat > /etc/NetworkManager/conf.d/90-ifsul-dhcp.conf <<'EOT'
[connection]
ipv4.dhcp-client-id=mac
ipv6.dhcp-duid=ll
EOT
    # Só regera os arquivos; a mudança vale no próximo boot (não derruba a rede agora)
    [ $mudou -eq 0 ] || netplan generate
}

# Snaps em segundo plano: baixam enquanto o apt trabalha
# maior trilha numérica do snap com versão estável publicada (ex.: 26)
snap_trilha_mais_nova() {
    snap info "$1" 2>/dev/null | awk '
        /^channels:/ { c = 1; next }
        c && $1 ~ /^[0-9]+\/stable:$/ && $2 != "--" { split($1, a, "/"); print a[1] }
    ' | sort -n | tail -n 1
}

snaps_inicia() {
    (
        snap wait system seed.loaded
        for item in "${SNAPS[@]}"; do
            nome=${item%%|*}; resto=${item#*|}; opts=${resto%%|*}
            if snap list "$nome" >/dev/null 2>&1; then
                echo "[OK] snap $nome (já instalado)"   # o snapd mantém atualizado
                continue
            fi
            if [ "$resto" != "$opts" ] && [ "${resto#*|}" = trilha ]; then
                t=$(snap_trilha_mais_nova "$nome")
                if [ -n "$t" ]; then opts="$opts --channel=$t/stable"
                else echo "snap $nome: trilha mais nova não encontrada, usando latest"; fi
            fi
            # Até 3 tentativas: o apt pode atualizar o snapd ao mesmo tempo e
            # reiniciá-lo no meio de uma instalação
            for t in 1 2 3; do
                snap install "$nome" $opts && break
                echo "snap $nome falhou (tentativa $t/3)"; sleep 30
            done
            if snap list "$nome" >/dev/null 2>&1; then
                echo "[OK] snap $nome"
            else
                echo "[FALHA] snap $nome"
            fi
        done
        snap remove snap-store 2>/dev/null
        echo "[FIM]"
    ) > "$SNAP_LOG" 2>&1 &
    SNAP_PID=$!
}

apt_base() {
    apt_update && apt_get full-upgrade
}

apt_remover() {
    local instalados=()
    for p in "${APT_REMOVER[@]}"; do
        dpkg -s "$p" >/dev/null 2>&1 && instalados+=("$p")
    done
    [ ${#instalados[@]} -eq 0 ] || apt_get purge "${instalados[@]}"
}

# Instala só os pacotes da lista que ainda faltam (pacotes novos na lista entram
# numa nova execução); com tudo instalado, não faz nada
apt_instalar() {
    local p faltam=()
    for p in "${APT_INSTALAR[@]}"; do
        [ "$(dpkg-query -W -f='${db:Status-Status}' "$p" 2>/dev/null)" = installed ] || faltam+=("$p")
    done
    if [ ${#faltam[@]} -eq 0 ]; then
        echo "Todos os ${#APT_INSTALAR[@]} pacotes já estão instalados."; return 0
    fi
    echo "Instalando: ${faltam[*]}"
    apt_update && apt_get install "${faltam[@]}"
}

packet_tracer() {
    if dpkg -s packettracer >/dev/null 2>&1 &&
       [ "$(dpkg-query -W -f='${Version}' packettracer)" = "9.0.1" ]; then
        echo "Packet Tracer 9.0.1 já instalado."; return 0
    fi
    baixa "$PT_URL" "$TMP/pt.deb" || return 1
    if ! echo "$PT_SHA256  $TMP/pt.deb" | sha256sum -c -; then
        echo "SHA-256 do Packet Tracer não confere - arquivo alterado ou corrompido."
        return 1
    fi
    apt_get install "$TMP/pt.deb"
}

spring_tools() {
    local url ver dir
    url=$(wget -qO- "$STS_PAGINA" | grep -m 1 -oE 'https://cdn\.spring\.io/spring-tools/release/dist/[^"]*-linux\.gtk\.x86_64\.tar\.gz')
    [ -n "$url" ] || { aviso "Link do Spring Tools não encontrado em $STS_PAGINA"; return 1; }
    ver=$(sed -E 's#.*/dist/([^/]+)/.*#\1#' <<< "$url")
    echo "Spring Tools mais novo: $ver"
    dir=/opt/sts-$ver
    if [ ! -x "$dir/SpringToolsForEclipse" ]; then
        baixa "$url" "$TMP/sts.tar.gz" &&
        tar -xzf "$TMP/sts.tar.gz" -C /opt/ || return 1
    fi
    # Remove atalhos e versões antigas (o script antigo usava sts-<versão>.desktop)
    rm -f /usr/share/applications/sts-*.desktop
    for d in /opt/sts-*; do [ "$d" != "$dir" ] && [ -d "$d" ] && rm -rf "$d"; done
    cat > /usr/share/applications/spring-tools.desktop <<EOT
[Desktop Entry]
Name=Spring Tools for Eclipse
Exec=$dir/SpringToolsForEclipse %u
Icon=$dir/icon.xpm
Type=Application
Categories=Development;IDE;
MimeType=x-scheme-handler/eclipse+command;x-scheme-handler/eclipse+mpc;
EOT
}

brmodelo() {
    mkdir -p /opt/brmodelo &&
    baixa "$BRMODELO_URL" /opt/brmodelo/brmodelo.jar &&
    baixa "$BRMODELO_ICON" /opt/brmodelo/icon.png &&
    baixa_repo brmodelo.desktop /usr/share/applications/brmodelo.desktop
}

# Bibliotecas de ciência de dados e IA no python3 dos usuários. Não dá para instalar
# TensorFlow/PyTorch com pip direto no Python do Ubuntu (ele é gerenciado pelo apt e
# bloqueia o pip). Então ficam num ambiente virtual em /opt/ia, feito com o próprio
# Python do sistema, e /opt/ia/bin vai para o início do PATH de todos os usuários:
# "python3", "python" e "pip" passam a ser os do ambiente. As ferramentas do Ubuntu
# chamam /usr/bin/python3 pelo caminho completo e não são afetadas.
# Versões antigas deste script usavam um Python 3.13 próprio (/opt/ia-python) e o
# comando python-ia: se encontrar isso, recria o ambiente e remove os dois.
python_ia() {
    local versao_sis versao_ia=""
    versao_sis=$(/usr/bin/python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])') || return 1
    [ -x /opt/ia/bin/python ] &&
        versao_ia=$(/opt/ia/bin/python -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null)

    if [ "$versao_ia" = "$versao_sis" ] && ia_ok; then
        echo "Ambiente /opt/ia já pronto, com o Python $versao_sis do sistema."
    else
        if [ -e /opt/ia ] && [ "$versao_ia" != "$versao_sis" ]; then
            echo "Recriando /opt/ia com o Python $versao_sis do sistema (antes: ${versao_ia:-?})."
            rm -rf /opt/ia
        fi
        command -v uv >/dev/null ||
            curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR=/usr/local/bin UV_NO_MODIFY_PATH=1 sh || return 1
        [ -x /opt/ia/bin/python ] ||
            UV_PYTHON_DOWNLOADS=never uv venv --python /usr/bin/python3 /opt/ia || return 1
        uv pip install --python /opt/ia/bin/python "${IA_PACOTES[@]}" &&
        # PyTorch só CPU: a versão padrão traz vários GB de bibliotecas CUDA
        uv pip install --python /opt/ia/bin/python torch --index-url https://download.pytorch.org/whl/cpu || return 1
    fi
    # pip do próprio ambiente, para "pip list"/"pip show" mostrarem as bibliotecas do
    # python3 dos usuários (o uv cria o ambiente sem pip)
    if [ ! -x /opt/ia/bin/pip ]; then
        uv pip install --python /opt/ia/bin/python pip || return 1
    fi
    # Python 3.13 que o uv tinha baixado para o ambiente antigo: não é mais usado
    if [ -d /opt/ia-python ]; then
        echo "Removendo o Python 3.13 antigo (/opt/ia-python)."
        rm -rf /opt/ia-python
    fi
    rm -f /usr/local/bin/python-ia      # comando antigo, não é mais necessário
    # /opt/ia/bin no início do PATH (sessão gráfica e terminais). É o mesmo mecanismo
    # do "activate" de um ambiente virtual: o Python acha o ambiente pelo caminho
    # por onde é chamado.
    cat > /etc/profile.d/ia-python.sh <<'EOT'
# python3, python e pip dos usuários = ambiente /opt/ia (bibliotecas de IA).
# Não vale para o root: scripts de sistema continuam com o Python do Ubuntu.
if [ "$(id -u)" -ne 0 ]; then
    case ":$PATH:" in
        *:/opt/ia/bin:*) ;;
        *) PATH="/opt/ia/bin:$PATH"; export PATH ;;
    esac
fi
EOT
    ia_ok && [ "$(runuser -u "$ALUNO" -- bash -lc 'command -v python3')" = /opt/ia/bin/python3 ]
}
ia_ok() {
    /opt/ia/bin/python -c 'import sklearn, matplotlib, pandas, seaborn, torch, tensorflow' >/dev/null 2>&1
}

docker_instalar() {
    if ! command -v docker >/dev/null; then
        curl -fsSL https://get.docker.com -o "$TMP/get-docker.sh" && sh "$TMP/get-docker.sh" || return 1
    fi
    # Docker Compose (comando "docker compose"): o get.docker.com já instala; garante
    # caso o Docker tenha vindo de outra forma
    if ! docker compose version >/dev/null 2>&1; then
        apt_get install docker-compose-plugin || return 1
    fi
    # AppArmor: o Ubuntu 26.04 já traz /etc/apparmor.d/rootlesskit, que libera user
    # namespaces para /usr/bin/rootlesskit (dono root). NÃO criar outro perfil para o
    # mesmo executável: dois perfis no mesmo caminho fazem o kernel negar a execução
    # ("fork/exec /proc/self/exe: permission denied" - testado na VM).
    # Remove perfis extras (do script antigo ou da documentação do Docker).
    for p in /etc/apparmor.d/usr.bin.rootlesskit /etc/apparmor.d/home.alunoinfo.bin.rootlesskit; do
        [ -f "$p" ] || continue
        apparmor_parser -R "$p" 2>/dev/null
        rm -f "$p"
    done
    if [ -f /etc/apparmor.d/rootlesskit ]; then
        apparmor_parser -r /etc/apparmor.d/rootlesskit
    else
        # Ubuntu sem o perfil oficial: cria um equivalente, com o mesmo nome
        cat > /etc/apparmor.d/rootlesskit <<'EOT'
abi <abi/4.0>,
include <tunables/global>

profile rootlesskit /usr/bin/rootlesskit flags=(unconfined) {
  userns,
  include if exists <local/rootlesskit>
}
EOT
        apparmor_parser -r /etc/apparmor.d/rootlesskit
    fi
}

usuario_aluno() {
    id "$ALUNO" >/dev/null 2>&1 || useradd -m -s /bin/bash -c "$ALUNO" "$ALUNO" || return 1
    echo "$ALUNO:$ALUNO" | chpasswd
    usermod -aG dialout "$ALUNO"
    id "$ADMIN" >/dev/null 2>&1 && usermod -aG dialout "$ADMIN"
    # Atalho do Firefox (janela privativa) - vai para o modelo da home
    runuser -u "$ALUNO" -- mkdir -p "/home/$ALUNO/.local/share/applications"
    baixa_repo firefox_firefox.desktop "/home/$ALUNO/.local/share/applications/firefox_firefox.desktop" &&
    chown "$ALUNO:$ALUNO" "/home/$ALUNO/.local/share/applications/firefox_firefox.desktop" || return 1
    # Packet Tracer 9: a "ativação" (menu, ícones, arquivos .pkt) é por usuário, em ~/.local.
    # O postinst só ativa para quem rodou o sudo; aqui ativa para o aluno (vai para o modelo da home).
    # DEBIAN_FRONTEND=noninteractive aceita a EULA sem abrir o leitor de texto.
    # SUDO_USER precisa ser removido: o pt-manage.sh usa essa variável para decidir
    # a home, e sem isso ativaria na home de quem rodou o sudo (testado na VM).
    if [ -x /usr/local/bin/packettracer ]; then
        (cd / && como_aluno env -u SUDO_USER -u SUDO_UID -u SUDO_GID DEBIAN_FRONTEND=noninteractive \
            /usr/local/bin/packettracer --pt-activate </dev/null)
        [ -f "/home/$ALUNO/.local/share/applications/CiscoPacketTracer-9.0.1.desktop" ] || return 1
    fi
}

docker_rootless_aluno() {
    local uid; uid=$(id -u "$ALUNO")
    [ -f "/home/$ALUNO/.config/systemd/user/docker.service" ] && return 0
    loginctl enable-linger "$ALUNO"
    for _ in $(seq 1 30); do [ -S "/run/user/$uid/bus" ] && break; sleep 1; done
    runuser -u "$ALUNO" -- env XDG_RUNTIME_DIR="/run/user/$uid" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        dockerd-rootless-setuptool.sh install
    local r=$?
    como_aluno docker context use rootless
    loginctl disable-linger "$ALUNO"
    return $r
}

ssh_config() {
    mkdir -p "/home/$ADMIN/.ssh" && chmod 700 "/home/$ADMIN/.ssh" &&
    baixa_repo ifsul_labs.pub "/home/$ADMIN/.ssh/authorized_keys" &&
    chmod 600 "/home/$ADMIN/.ssh/authorized_keys" &&
    chown -R "$ADMIN:$ADMIN" "/home/$ADMIN/.ssh" || return 1
    # Arquivo próprio em sshd_config.d (vale antes do sshd_config principal)
    cat > /etc/ssh/sshd_config.d/10-ifsul.conf <<EOT
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
AllowUsers $ADMIN
EOT
    sshd -t || return 1
    systemctl enable ssh && systemctl try-reload-or-restart ssh
}

mysql_config() {
    systemctl enable --now mysql || return 1
    # Só na primeira vez (root ainda autentica pelo socket). MySQL 8.4 não tem mais mysql_native_password
    if mysql -uroot -e 'SELECT 1' >/dev/null 2>&1; then
        mysql -uroot -e "ALTER USER 'root'@'localhost' IDENTIFIED WITH caching_sha2_password BY 'root';"
    else
        mysql -uroot -proot -e 'SELECT 1' >/dev/null 2>&1
    fi
}

mongodb() {
    local codinome base serie="" s k ok=""
    local chave=/usr/share/keyrings/mongodb-server.asc
    codinome=$(. /etc/os-release && echo "$VERSION_CODENAME")
    base="https://repo.mongodb.org/apt/ubuntu/dists/$codinome/mongodb-org"
    # Série mais nova que já tem o pacote mongodb-org para esta versão do Ubuntu
    # (o repositório cria a pasta da série antes de publicar os pacotes)
    for s in $(wget -qO- "https://s3.amazonaws.com/repo.mongodb.org?prefix=apt/ubuntu/dists/$codinome/mongodb-org/&delimiter=/" |
               grep -oE 'mongodb-org/[0-9]+\.[0-9]+/' | cut -d/ -f2 | sort -rV); do
        if saida_contem '^Package: mongodb-org$' sh -c "wget -qO- '$base/$s/multiverse/binary-amd64/Packages.gz' | gunzip"; then
            serie=$s; break
        fi
    done
    [ -n "$serie" ] || { aviso "Nenhuma série do MongoDB para o Ubuntu $codinome"; return 1; }
    echo "MongoDB mais novo para $codinome: série $serie"
    # Chave da série (server-8.0.asc) ou da versão maior (server-9.asc), aceita só
    # se for ela que assina o repositório
    baixa "$base/$serie/Release" "$TMP/Release" &&
    baixa "$base/$serie/Release.gpg" "$TMP/Release.gpg" || return 1
    for k in "$serie" "${serie%%.*}"; do
        baixa "https://pgp.mongodb.com/server-$k.asc" "$TMP/mongo.asc" 2>/dev/null || continue
        gpg --dearmor < "$TMP/mongo.asc" > "$TMP/mongo.gpg" 2>/dev/null &&
        gpgv --keyring "$TMP/mongo.gpg" "$TMP/Release.gpg" "$TMP/Release" >/dev/null 2>&1 &&
        { ok=1; break; }
    done
    [ -n "$ok" ] || { aviso "Chave do MongoDB $serie não encontrada ou não confere"; return 1; }
    install -m 644 "$TMP/mongo.asc" "$chave" || return 1
    rm -f /usr/share/keyrings/mongodb-server-*.asc
    cat > /etc/apt/sources.list.d/mongodb-org.sources <<EOT
Types: deb
URIs: https://repo.mongodb.org/apt/ubuntu
Suites: $codinome/mongodb-org/$serie
Components: multiverse
Architectures: amd64
Signed-By: $chave
EOT
    apt_update && apt_get install mongodb-org || return 1
    systemctl enable mongod && systemctl restart mongod || return 1
    # Escuta só em 127.0.0.1 (padrão do pacote), sem autenticação: uso local nas aulas
    local i
    for i in $(seq 30); do
        saida_contem '^1$' mongosh --quiet --eval 'db.runCommand({ping: 1}).ok' && return 0
        sleep 1
    done
    aviso "mongod não respondeu (o MongoDB exige CPU com AVX)"; return 1
}

apache_config() {
    # Aluno e PHP (www-data) podem escrever; os demais usuários não (antes era 777)
    chown -R "$ALUNO:www-data" /var/www/html &&
    find /var/www/html -type d -exec chmod 2775 {} + &&
    find /var/www/html -type f -exec chmod 664 {} +
}

visual() {
    baixa_repo ifsul.png /usr/share/backgrounds/ifsul.png &&
    baixa_repo defaultsifsul.sh /etc/profile.d/defaultsifsul.sh || return 1
    # Esconde o administrador da tela de login
    if id "$ADMIN" >/dev/null 2>&1; then
        local f=/var/lib/AccountsService/users/$ADMIN
        mkdir -p /var/lib/AccountsService/users
        # O AccountsService grava SystemAccount=false sozinho; e com a chave repetida
        # vale a última. Então remove todas e grava uma só, logo após [User].
        touch "$f"
        sed -i '/^SystemAccount=/d' "$f"
        if ! grep -q '^\[User\]' "$f"; then
            if [ -s "$f" ]; then sed -i '1i [User]' "$f"; else echo "[User]" > "$f"; fi
        fi
        sed -i '/^\[User\]/a SystemAccount=true' "$f"
        [ "$(grep -c '^SystemAccount=' "$f")" -eq 1 ] || return 1
    fi
}

swap() {
    [ -f /swapfile ] && return 0
    fallocate -l "${SWAP_GB}G" /swapfile && chmod 600 /swapfile &&
    mkswap /swapfile && swapon /swapfile || return 1
    grep -q '^/swapfile ' /etc/fstab || echo "/swapfile none swap sw 0 0" >> /etc/fstab
}

# Home do aluno restaurada de um modelo ao sair da sessão e no boot
home_limpa() {
    local uid; uid=$(id -u "$ALUNO")
    systemctl stop "user@$uid.service"
    # Processos do aluno que sobraram das etapas anteriores (snaps, Packet Tracer)
    # ainda podem estar gravando cache na home durante a cópia
    pkill -KILL -u "$ALUNO" 2>/dev/null; sleep 1
    mkdir -p /var/lib/alunoinfo-modelo && chmod 700 /var/lib/alunoinfo-modelo
    # código 24 = arquivos que sumiram durante a cópia (caches): não é erro
    rsync -a --delete --exclude=.local/share/docker "/home/$ALUNO/" /var/lib/alunoinfo-modelo/home/
    case $? in 0|24) ;; *) return 1 ;; esac

    cat > /usr/local/sbin/limpar-alunoinfo <<EOT
#!/bin/bash
# Restaura /home/$ALUNO a partir do modelo (roda como root, fora da sessão)
ALUNO=$ALUNO
EOT
    cat >> /usr/local/sbin/limpar-alunoinfo <<'EOT'
# Espera a sessão que está saindo terminar; se outra sessão já começou, não mexe
for i in $(seq 1 30); do
    STATE=$(loginctl show-user "$ALUNO" -p State --value 2>/dev/null)
    case "$STATE" in active|online) sleep 1 ;; *) break ;; esac
done
case "$STATE" in active|online) exit 0 ;; esac
systemctl stop "user@$(id -u "$ALUNO").service"
pkill -KILL -u "$ALUNO"
rsync -a --delete /var/lib/alunoinfo-modelo/home/ "/home/$ALUNO/"
crontab -r -u "$ALUNO" 2>/dev/null
find /tmp /var/tmp /dev/shm -xdev -user "$ALUNO" -delete 2>/dev/null
# Senha, nome e foto padrão (caso o aluno tenha alterado)
echo "$ALUNO:$ALUNO" | chpasswd
usermod -c "$ALUNO" "$ALUNO"
rm -f "/var/lib/AccountsService/icons/$ALUNO"
exit 0
EOT
    chmod 755 /usr/local/sbin/limpar-alunoinfo

    cat > /etc/systemd/system/limpar-alunoinfo.service <<'EOT'
[Unit]
Description=Restaura a home do aluno a partir do modelo
After=local-fs.target
Before=display-manager.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/limpar-alunoinfo

[Install]
WantedBy=multi-user.target
EOT
    systemctl daemon-reload && systemctl enable limpar-alunoinfo.service || return 1

    # Gatilho ao sair da sessão gráfica (o GDM 50 não tem mais PostSession; usa PAM)
    cat > /usr/local/sbin/limpar-alunoinfo-pam <<EOT
#!/bin/sh
[ "\$PAM_USER" = "$ALUNO" ] && systemctl start --no-block limpar-alunoinfo.service
exit 0
EOT
    chmod 755 /usr/local/sbin/limpar-alunoinfo-pam
    grep -q limpar-alunoinfo-pam /etc/pam.d/gdm-password ||
        echo "session optional pam_exec.so quiet type=close_session /usr/local/sbin/limpar-alunoinfo-pam" >> /etc/pam.d/gdm-password
    # Substitui o antigo @reboot do crontab do root (agora feito pelo serviço).
    # Só mexe se a linha existir (com crontab vazio o grep -v "falha" e derrubava a etapa)
    if saida_contem "$ALUNO:$ALUNO" crontab -l; then
        crontab -l | grep -v "$ALUNO:$ALUNO" | crontab -
    fi
    return 0
}

snaps_aguarda() {
    msg "Aguardando os snaps terminarem (log: $SNAP_LOG)"
    wait "$SNAP_PID"
    cat "$SNAP_LOG" | grep -E '^\[(OK|FALHA)\]'
    snap connect mysql-workbench-community:password-manager-service :password-manager-service 2>/dev/null
    snap connect arduino:raw-usb 2>/dev/null
    ! grep -q '^\[FALHA\]' "$SNAP_LOG"
}

limpeza_final() {
    apt_get autoremove --purge && apt_get clean
}

# ----------------------------------------------------------------------------
# Execução
# ----------------------------------------------------------------------------
# --sempre: a etapa verifica sozinha o que falta e roda em toda execução.
# As demais são puladas quando já concluídas (veja etapa_feita).
passo "Identidade dos clones (1º boot)"             identidade
passo --sempre "Nome da máquina (FOG)"              nome_fog
passo --sempre "Senha do administrador ($ADMIN)"    senha_root
passo "Rede (netplan e DHCP por MAC)"               rede
snaps_inicia
passo "Atualização do sistema"                      apt_base
passo --sempre "Remoção de pacotes desnecessários"  apt_remover
passo --sempre "Pacotes do apt (inclui o JDK)"      apt_instalar
passo --sempre "Packet Tracer 9.0.1"                packet_tracer
passo "Spring Tools"                                spring_tools
passo "brModelo"                                    brmodelo
passo "Docker"                                      docker_instalar
passo "Usuário $ALUNO"                              usuario_aluno
passo --sempre "Python com bibliotecas de IA"       python_ia
passo "Docker rootless do $ALUNO"                   docker_rootless_aluno
passo "MySQL"                                       mysql_config
passo "MongoDB"                                     mongodb
passo "Apache (/var/www/html)"                      apache_config
passo "Wallpaper, defaults e login"                 visual
passo --sempre "Swap de ${SWAP_GB} GB"              swap
passo --sempre "Snaps"                              snaps_aguarda
passo "Home do $ALUNO limpa a cada sessão"          home_limpa
passo "SSH (somente $ADMIN com chave)"              ssh_config
passo --sempre "Limpeza do apt"                     limpeza_final

# ----------------------------------------------------------------------------
# Resumo
# ----------------------------------------------------------------------------
echo
echo "===== setupifsul.sh - fim: $(date) ====="
if [ ${#FALHAS[@]} -eq 0 ]; then
    msg "Tudo certo. Reinicie a máquina para concluir."
    exit 0
else
    printf '\n\033[1;31mEtapas com FALHA (detalhes em %s):\033[0m\n' "$LOG"
    printf '  - %s\n' "${FALHAS[@]}"
    echo "Corrija o problema e execute o script de novo: as etapas já concluídas são puladas."
    exit 1
fi
