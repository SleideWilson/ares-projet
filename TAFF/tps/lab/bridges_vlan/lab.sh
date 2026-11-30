#!/usr/bin/env bash
set -euo pipefail

# Lab autonome : tous les liens, y compris le bridge, vivent dans ces namespaces.
names=(tp4_switch tp4_client tp4_server tp4_other)
state=/run/ares-tp4-bridges
fail() { printf '%s\n' "$*" >&2; exit 1; }
exists() { ip netns list | awk '{print $1}' | grep -Fxq "$1"; }
[[ $EUID -eq 0 ]] || fail "Utiliser sudo $0 {setup|check|add-vrf|check-vrf|reset} dans une VM de TP."
for tool in ip bridge ping sysctl; do command -v "$tool" >/dev/null || fail "Outil absent : $tool"; done

case ${1:-} in
setup)
    [[ ! -e $state ]] || fail "État TP4 existant ; conserver les preuves puis utiliser reset."
    for ns in "${names[@]}"; do
        ! exists "$ns" || fail "Namespace déjà présent : $ns ; aucune modification effectuée."
    done
    mkdir "$state"
    created=()
    rollback() {
        for ns in "${created[@]}"; do ip netns del "$ns" || true; done
        rmdir "$state"
    }
    trap rollback ERR
    for ns in "${names[@]}"; do
        ip netns add "$ns"
        created+=("$ns")
        ip -n "$ns" link set lo up
    done
    ip netns exec tp4_switch sysctl -qw net.ipv4.ip_forward=0
    ip -n tp4_switch link add br0 type bridge vlan_filtering 1 vlan_default_pvid 0
    ip -n tp4_switch link set br0 up
    for spec in 'client 10 110' 'server 20 110' 'other 30 120'; do
        read -r host octet vlan <<< "$spec"
        ip -n tp4_switch link add "$host" type veth peer name "peer-$host"
        ip -n tp4_switch link set "peer-$host" netns "tp4_$host"
        ip -n "tp4_$host" link set "peer-$host" name eth0
        ip -n "tp4_$host" addr add "10.44.0.$octet/24" dev eth0
        ip -n "tp4_$host" link set eth0 up
        ip -n tp4_switch link set "$host" master br0
        ip netns exec tp4_switch bridge vlan add dev "$host" vid "$vlan" pvid untagged
        ip -n tp4_switch link set "$host" up
    done
    trap - ERR
    printf '%s\n' 'TP4 prêt : client/server VLAN110 ; other VLAN120. Lancer check.'
    ;;
add-vrf)
    [[ -d $state ]] || fail 'État TP4 absent ; préparer le lab.'
    for ns in "${names[@]}"; do exists "$ns" || fail "Namespace absent : $ns"; done
    [[ $(ip netns exec tp4_switch sysctl -n net.ipv4.ip_forward) == 0 ]] ||
        fail 'Forwarding IPv4 actif ; aucune modification effectuée.'
    # N'accepter que la référence access111/access111/access120, avant mutation.
    for spec in 'client 111' 'server 111' 'other 120'; do
        read -r port vlan <<< "$spec"
        ip netns exec tp4_switch bridge vlan show dev "$port" |
            awk -v port="$port" -v vlan="$vlan" '
                NR > 1 { n++; if ($1 != port || $2 != vlan || $3 != "PVID" ||
                    $4 != "Egress" || $5 != "Untagged" || NF != 5) bad=1 }
                END { exit (n != 1 || bad) }' || fail "Port $port hors référence VLAN$vlan."
    done
    for dev in vrf-blue vrf-red br0.111 br0.120; do
        if ip -n tp4_switch link show dev "$dev" >/dev/null 2>&1; then
            fail "Interface déjà présente : $dev ; aucune modification effectuée."
        fi
    done
    for table in 1041 1042; do
        routes=$(ip -n tp4_switch route show table "$table" 2>/dev/null || true)
        [[ -z $routes ]] || fail "Table $table déjà utilisée ; aucune modification effectuée."
    done
    # Le bridge n'a initialement aucun VLAN self ; ne pas écraser un ajout externe.
    [[ $(ip netns exec tp4_switch bridge vlan show dev br0 | wc -l) -eq 1 ]] ||
        fail 'VLAN self déjà présent sur br0 ; aucune modification effectuée.'
    ip -n tp4_switch -d link show br0 | grep -q 'vlan_filtering 1' ||
        fail 'Filtrage VLAN désactivé ; aucune modification effectuée.'
    bash "$0" check || fail 'Référence L2 non valide ; ajout VRF refusé.'
    created=()
    self_vlans=()
    rollback_vrf() {
        for ((i=${#created[@]}-1; i>=0; i--)); do
            ip -n tp4_switch link del "${created[i]}" || true
        done
        for vlan in "${self_vlans[@]}"; do
            ip netns exec tp4_switch bridge vlan del dev br0 vid "$vlan" self || true
        done
        for table in 1041 1042; do ip -n tp4_switch route flush table "$table" 2>/dev/null || true; done
        printf '%s\n' 'Ajout VRF annulé ; vérifier le support VRF du noyau et les droits réseau.' >&2
    }
    trap rollback_vrf ERR
    for spec in 'blue 1041 111' 'red 1042 120'; do
        read -r color table vlan <<< "$spec"
        ip -n tp4_switch link add "vrf-$color" type vrf table "$table"
        created+=("vrf-$color")
        ip -n tp4_switch link set "vrf-$color" up
        ip -n tp4_switch route add table "$table" unreachable default metric 4278198272
        ip netns exec tp4_switch bridge vlan add dev br0 vid "$vlan" self
        self_vlans+=("$vlan")
        ip -n tp4_switch link add link br0 name "br0.$vlan" type vlan id "$vlan"
        created+=("br0.$vlan")
        ip -n tp4_switch link set "br0.$vlan" master "vrf-$color"
        ip -n tp4_switch addr add 10.44.0.254/24 dev "br0.$vlan"
        ip -n tp4_switch link set "br0.$vlan" up
    done
    trap - ERR
    printf '%s\n' 'VRF ajoutées dans tp4_switch : blue/table1041/VLAN111 ; red/table1042/VLAN120.'
    ;;
check-vrf)
    [[ -d $state ]] || fail 'État TP4 absent ; préparer le lab.'
    [[ $(ip netns exec tp4_switch sysctl -n net.ipv4.ip_forward) == 0 ]] ||
        fail 'Forwarding IPv4 actif dans tp4_switch.'
    ip -n tp4_switch rule show | grep -q l3mdev || fail 'Règle l3mdev absente.'
    for spec in 'blue 1041 111' 'red 1042 120'; do
        read -r color table vlan <<< "$spec"
        ip -n tp4_switch -d link show "vrf-$color" | grep -q "vrf table $table" || fail "Table de vrf-$color incorrecte."
        ip -n tp4_switch -o link show "br0.$vlan" | grep -q "master vrf-$color" || fail "Rattachement de br0.$vlan incorrect."
        ip -n tp4_switch route show table "$table" | grep -q '^unreachable default' || fail "Route par défaut de $table incorrecte."
        route=$(ip -n tp4_switch route get 10.44.0.20 vrf "vrf-$color")
        [[ $route == *"dev br0.$vlan table $table"* ]] || fail "Chemin inattendu dans vrf-$color."
        printf '%s\n' "$route"
    done
    for spec in 'blue 10' 'blue 20' 'red 30'; do
        read -r color octet <<< "$spec"
        ip netns exec tp4_switch ping -n -I "vrf-$color" -c 2 -W 1 "10.44.0.$octet"
    done
    for spec in 'blue 30' 'red 10' 'red 20'; do
        read -r color octet <<< "$spec"
        if ip netns exec tp4_switch ping -n -I "vrf-$color" -c 1 -W 1 "10.44.0.$octet"; then
            fail "Isolation perdue : vrf-$color -> 10.44.0.$octet"
        else
            status=$?
            [[ $status -eq 1 ]] || fail "Erreur du test ping : code $status"
        fi
    done
    printf '%s\n' 'VRF vérifiées : tables distinctes, mêmes préfixes, communications attendues et refus.'
    ;;
check)
    [[ -d $state ]] || fail 'État TP4 absent ; préparer le lab.'
    for ns in "${names[@]}"; do exists "$ns" || fail "Namespace absent : $ns"; done
    ip netns exec tp4_client ping -n -c 2 -W 1 10.44.0.20
    ip netns exec tp4_server ping -n -c 2 -W 1 10.44.0.10
    for spec in 'client 30' 'server 30' 'other 10' 'other 20'; do
        read -r host octet <<< "$spec"
        # Un code 2 (erreur d'exécution) ne constitue pas une preuve d'isolation.
        if ip netns exec "tp4_$host" ping -n -c 1 -W 1 "10.44.0.$octet"; then
            fail "Isolation perdue : $host -> 10.44.0.$octet"
        else
            status=$?
            [[ $status -eq 1 ]] || fail "Erreur du test ping : code $status"
        fi
    done
    ip netns exec tp4_switch bridge vlan show
    printf '%s\n' 'Référence vérifiée : communication client/serveur et refus inter-VLAN.'
    ;;
reset)
    [[ -d $state ]] || fail 'État TP4 absent : refus de supprimer des namespaces non suivis.'
    if [[ -e $state/incident-tp4.lock ]]; then
        [[ -f $state/incident-tp4.lock && ! -L $state/incident-tp4.lock ]] || fail 'Verrou incident invalide.'
        command -v flock >/dev/null || fail 'Outil absent : flock (util-linux).'
        exec 9<> "$state/incident-tp4.lock"
        flock -n 9 || fail 'Incident en cours : attendre la fin du programme avant reset.'
    fi
    for ns in "${names[@]}"; do
        if exists "$ns"; then
            [[ -z $(ip netns pids "$ns") ]] || fail "Processus dans $ns : arrêter les captures avant reset."
        fi
    done
    for ns in "${names[@]}"; do
        if exists "$ns"; then ip netns del "$ns"; fi
    done
    rm -f -- "$state/incident-tp4.json" "$state/incident-tp4.lock"
    rmdir "$state"
    printf '%s\n' 'Namespaces du TP4 supprimés ; fichiers de preuves conservés.'
    ;;
*) fail "Usage : sudo $0 {setup|check|add-vrf|check-vrf|reset}" ;;
esac
