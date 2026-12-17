#!/usr/bin/env bash
# =============================================================================
#  coffre.sh — Coffre-fort chiffré : fichier de 5G, LUKS2, ext4
#
#  Usage : ./coffre.sh install | open | close
#          ./coffre.sh gpg-gen | gpg-export pub|sec <id> | gpg-import
#          ./coffre.sh ssh-template | ssh-import [hôte]
#
#  À lancer en utilisateur normal : les commandes root passent par sudo.
#  Auteurs : Mohammed Ramzi ZERHOUNI & Youssef EL BOUKAILI — ESGI, Linux administration avancée
# =============================================================================
set -euo pipefail
umask 077                          # tout fichier créé n'est lisible que par moi

# --- Paramètres ---------------------------------------------------------------
IMG="$HOME/.coffre.img"            # fichier qui contient le coffre chiffré
SIZE_MB=${SIZE_MB:-5120}           # taille : 5G
MNT="$HOME/coffre"                 # point de montage du coffre ouvert
MAP="coffre_$(id -un)"             # volume déchiffré : /dev/mapper/$MAP
SSH_CFG="$MNT/ssh/config"          # config ssh du coffre (ssh -F)
LINK="$HOME/.evsh_aliases"         # lien symbolique vers le fichier d'alias du coffre

# --- Petits utilitaires -------------------------------------------------------
ok()  { echo "[+] $*"; }
die() { echo "[x] $*" >&2; exit 1; }
yes_no() { local r; read -rp "$1 (o/N) " r || true; [[ $r == [oO]* ]]; }
# Phrase de passe GPG lue une fois, puis transmise à gpg par stdin (jamais en argument)
ask_pass() { read -rsp "Phrase de passe GPG : " PASS; echo; }
gpgp() { gpg --batch --pinentry-mode loopback --passphrase-fd 0 "$@" <<<"$PASS"; }

# =============================================================================
#  Partie I & IV — Installer, ouvrir, fermer
# =============================================================================
install_env() {
    [[ -e $IMG ]] && die "Le coffre existe déjà : $IMG"
    # Fichier rempli d'aléatoire : l'espace libre est indiscernable des données chiffrées
    dd if=/dev/urandom of="$IMG" bs=1M count="$SIZE_MB" status=progress
    # Chiffrement LUKS2 (cryptsetup demande et confirme la phrase de passe)
    sudo cryptsetup luksFormat -q -y --type luks2 "$IMG"
    sudo cryptsetup open "$IMG" "$MAP"
    # Système de fichiers ext4 dont l'utilisateur est propriétaire
    sudo mkfs.ext4 -q -L coffre -E root_owner="$(id -u):$(id -g)" "/dev/mapper/$MAP"
    mkdir -p "$MNT"
    sudo mount -o nosuid,nodev,noexec "/dev/mapper/$MAP" "$MNT"
    mkdir -p "$MNT/gpg" "$MNT/ssh/keys"
    ssh_template
    ok "Coffre installé et ouvert dans $MNT"
    # Propositions : clef GPG et import d'un hôte ssh
    if yes_no "Générer une clef GPG ?"; then gpg_gen; fi
    if yes_no "Importer un hôte de ~/.ssh/config ?"; then ssh_import; fi
    perms
}

open_env() {
    if mountpoint -q "$MNT"; then ok "Coffre déjà ouvert"; return; fi
    sudo chattr -i "$IMG"          # retire la protection posée à la fermeture
    sudo cryptsetup open "$IMG" "$MAP" || { sudo chattr +i "$IMG"; die "Mauvaise phrase de passe"; }
    sudo mount -o nosuid,nodev,noexec "/dev/mapper/$MAP" "$MNT"
    ok "Coffre ouvert dans $MNT (alias : source $LINK)"
}

close_env() {
    if mountpoint -q "$MNT"; then sudo umount "$MNT"; fi
    if [[ -e /dev/mapper/$MAP ]]; then sudo cryptsetup close "$MAP"; fi
    sudo chattr +i "$IMG"          # immuable : ni suppression ni écrasement, même par root
    ok "Coffre fermé"
}

# Permissions & attributs : dossiers 700, fichiers 600,
# clefs privées (ssh et GPG) en lecture seule 400 + immuables (chattr +i)
perms() {
    chmod 600 "$IMG"
    sudo chattr -R -i "$MNT"
    find "$MNT" -path "$MNT/lost+found" -prune -o \
         -type d -exec chmod 700 {} + -o -type f -exec chmod 600 {} +
    find "$MNT/ssh/keys" "$MNT/gpg" -type f \( -name '*.sec.asc' -o -path '*/keys/*' ! -name '*.pub' \) \
         -exec chmod 400 {} + -exec sudo chattr +i {} +
}

# =============================================================================
#  Partie II & IV — GPG
# =============================================================================
gpg_gen() {
    local name email
    read -rp "Nom : " name
    read -rp "E-mail : " email
    ask_pass
    # Génération automatique : ed25519 (signature) + cv25519 (chiffrement), valable 1 an
    gpgp --quick-gen-key "$name <$email>" default default 1y
    # Clef générée par l'utilisateur => export de la clef publique dans le coffre
    gpg --armor --export "$email" > "$MNT/gpg/$email.pub.asc"
    ok "Clef publique exportée : $MNT/gpg/$email.pub.asc"
    # Clef privée (changement de poste) : elle reste chiffrée par sa phrase de passe,
    # n'est stockée que dans le coffre et devient lecture seule + immuable (perms)
    if yes_no "Exporter aussi la clef privée dans le coffre ?"; then
        rm -f "$MNT/gpg/$email.sec.asc"
        gpgp --armor --export-secret-keys "$email" > "$MNT/gpg/$email.sec.asc"
        ok "Clef privée exportée : $MNT/gpg/$email.sec.asc"
    fi
}

# Trousseau -> coffre : gpg-export pub|sec <id ou e-mail>
gpg_export() {
    local type=${1:?pub ou sec} id=${2:?identifiant ou e-mail de la clef}
    local out="$MNT/gpg/$id.$type.asc"
    rm -f "$out"                   # un ancien export en lecture seule (400) bloquerait l'écriture
    if [[ $type == sec ]]; then
        ask_pass; gpgp --armor --export-secret-keys "$id" > "$out"
    else
        gpg --armor --export "$id" > "$out"
    fi
    [[ -s $out ]] || { rm -f "$out"; die "Clef introuvable : $id"; }
    ok "Exporté : $out"
}

# Coffre -> trousseau : choix d'un fichier exporté dans le coffre
gpg_import() {
    local f
    PS3="Fichier à importer : "
    select f in "$MNT"/gpg/*.asc; do [[ -n $f ]] && break; done || true
    [[ -n ${f:-} ]] || die "Aucun fichier choisi"
    if [[ $f == *.sec.asc ]]; then ask_pass; gpgp --import "$f"; else gpg --import "$f"; fi
    ok "Importé : $f"
}

# =============================================================================
#  Partie III — SSH
# =============================================================================
ssh_template() {
    if [[ -f $SSH_CFG ]] && ! yes_no "Écraser $SSH_CFG ?"; then return 0; fi
    # "Host *" en tête : ses réglages sûrs s'imposent à tous les hôtes importés ensuite
    cat > "$SSH_CFG" <<EOF
# Config SSH du coffre — utilisation : ssh -F $SSH_CFG <hôte>  (alias : evsh)
# Modèle d'hôte :
#   Host serveur
#       HostName 192.0.2.10
#       User admin
#       IdentityFile $MNT/ssh/keys/id_ed25519

Host *
    IdentitiesOnly yes
    ForwardAgent no
    ForwardX11 no
    HashKnownHosts yes
EOF
    # Fichier d'alias dans le coffre + lien symbolique dans le home, chargé par ~/.bashrc
    echo "alias evsh=\"ssh -F $SSH_CFG\"" > "$MNT/aliases"
    ln -sfn "$MNT/aliases" "$LINK"
    grep -qF "$LINK" ~/.bashrc || echo "[ -r $LINK ] && . $LINK" >> ~/.bashrc
    ok "Template ssh : $SSH_CFG — alias : $LINK"
}

# ssh-import [hôte] : copie un bloc "Host" de ~/.ssh/config et sa paire de clefs dans le coffre
ssh_import() {
    local host=${1:-} hosts block key
    # 1. Choix de l'hôte parmi ceux de ~/.ssh/config (jokers exclus)
    if [[ -z $host ]]; then
        mapfile -t hosts < <(awk 'tolower($1)=="host" {for (i=2; i<=NF; i++) if ($i !~ /[*?]/) print $i}' ~/.ssh/config)
        PS3="Hôte à importer : "
        select host in "${hosts[@]}"; do [[ -n $host ]] && break; done || true
    fi
    [[ -n ${host:-} ]] || die "Aucun hôte choisi"
    # 2. Extraction du bloc "Host ..." qui contient cet hôte
    block=$(awk -v h="$host" 'tolower($1)=="host" {f=0; for (i=2; i<=NF; i++) if ($i==h) f=1} f' ~/.ssh/config)
    [[ -n $block ]] || die "Hôte introuvable : $host"
    # 3. Copie de la paire de clefs (IdentityFile, avec ~ et %d remplacés par le home)
    key=$(awk 'tolower($1)=="identityfile" {print $2; exit}' <<<"$block" | tr -d '"')
    key=${key/#\~/$HOME}; key=${key//%d/$HOME}
    if [[ -f $key ]]; then
        cp -f "$key" "$MNT/ssh/keys/"
        if [[ -f $key.pub ]]; then cp -f "$key.pub" "$MNT/ssh/keys/"; fi
        # 4. L'IdentityFile pointe maintenant vers la clef du coffre
        block=$(sed -E "s|^([[:space:]]*IdentityFile[[:space:]]+).*|\1$MNT/ssh/keys/${key##*/}|I" <<<"$block")
    fi
    printf '\n%s\n' "$block" >> "$SSH_CFG"
    ok "Hôte $host importé (test : evsh $host)"
}

# =============================================================================
#  Programme principal
# =============================================================================
case ${1:-} in
    install) install_env ;;
    open)    open_env ;;
    close)   close_env ;;
    gpg-gen|gpg-export|gpg-import|ssh-template|ssh-import)
        mountpoint -q "$MNT" || die "Coffre fermé : lancez '$0 open'"
        sudo chattr -R -i "$MNT"   # lève l'immuabilité le temps de l'opération…
        trap perms EXIT            # …et réapplique permissions/attributs à la fin, même en cas d'erreur
        cmd=${1//-/_}; shift       # ex. gpg-gen -> gpg_gen
        "$cmd" "$@" ;;
    *) sed -n '4,8p' "$0" | cut -c4-; exit 1 ;;
esac
