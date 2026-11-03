#!/usr/bin/env bash
set -euo pipefail

# A sector meeting its parent across a fault with throw: its boundary cells
# (3,1,k) touch the parent's (4,1,k-1) through non-neighbour connections, not
# their Cartesian neighbours (4,1,k). Heat has to cross where the cells touch,
# including where MULTX seals the connection from (3,1,3) to flow, since the
# parent's thermal transmissibility ignores multipliers.
#
# From a DUMPFLUX file, which records the parent's thermal transmissibilities
# (FLXTHTR), and with both runs taking the same steps to tight tolerances, the
# sector reproduces the parent's block temperatures. Conducting nothing across
# the sealed connection leaves (3,1,3) 0.06 C off.
#
# make_flux rebuilds the parent's grid for the thermal transmissibilities and
# the connections sealed to flow, which the parent's EGRID leaves out, so its
# file conducts as the DUMPFLUX one does; the sector is off by what the
# restart's single precision leaves, some thousandths of a degree, in the
# pressures above all. Without the grid (--no-parent-grid)
# it has neither, and the reduced run fills FLXTHTR in per side of its
# boundary cells, which across this fault sends the heat to the cells they
# touch, but cannot tell the end of the thrown block from a sealed contact; it
# follows the parent more loosely.

flow_bin="$1"
make_flux_bin="$2"
summary_bin="$3"
parent_deck="$4"
sector_deck="$5"

# The same with the sequential temperature model (TEMP) instead of THERMAL.
if [[ "${6:-}" == "TEMP" ]]; then
    mkdir -p temp_decks
    for deck in "$parent_deck" "$sector_deck"; do
        sed 's/^THERMAL$/TEMP/' "$deck" > "temp_decks/$(basename "$deck")"
    done
    parent_deck="$(pwd)/temp_decks/$(basename "$parent_deck")"
    sector_deck="$(pwd)/temp_decks/$(basename "$sector_deck")"
fi

parent_base="$(basename "$parent_deck" .DATA)"
sector_base="$(basename "$sector_deck" .DATA)"
keys="BTEMP:3,1,2 BTEMP:3,1,3"
days="30 60 90"
tight=(--solver-max-time-step-in-days=2
       --tolerance-cnv=1e-7 --tolerance-cnv-relaxed=1e-7 --tolerance-mb=1e-10
       --tolerance-energy-balance=1e-10 --tolerance-energy-balance-relaxed=1e-10)

cp "$parent_deck" "${parent_base}.DATA"
"$flow_bin" "${parent_base}.DATA" --output-dir="$(pwd)" "${tight[@]}" > fault_parent.log 2>&1
grep -q "End of simulation" fault_parent.log

run_sector() {
    local dir="$1" flux="$2"
    rm -rf "$dir"
    mkdir -p "$dir"
    cp "$sector_deck" "${dir}/${sector_base}.DATA"
    cp "$flux" "${dir}/${parent_base}.FLUX"
    (cd "$dir" && "$flow_bin" "${sector_base}.DATA" --output-dir=. "${tight[@]}" > use.log 2>&1) || {
        echo "check-flux-thermal-fault: reduced run in ${dir} failed" >&2
        tail -20 "${dir}/use.log" >&2
        exit 1
    }
}

run_sector dump "${parent_base}.FLUX"

# make_flux needs the region as a FLUXNUM file: I 1-3 of 6, every layer.
{
    echo "FLUXNUM"
    for _ in $(seq 4); do echo "3*1 3*0"; done
    echo "/"
} > fault_sector.grdecl
make_flux() {
    local output="$1"
    shift
    "$make_flux_bin" --parent="$parent_base" --fluxnum=fault_sector.grdecl \
                     --regions=1 --output="$output" "$@" > "${output%.FLUX}.log" 2>&1 || {
        echo "check-flux-thermal-fault: make_flux $* failed" >&2
        cat "${output%.FLUX}.log" >&2
        exit 1
    }
}
make_flux fault_make_flux.FLUX
grep -q "with 7 boundary faces" fault_make_flux.log || {
    echo "check-flux-thermal-fault: make_flux did not find the sealed connection" >&2
    tail -1 fault_make_flux.log >&2
    exit 1
}
run_sector made fault_make_flux.FLUX
if grep -q "no thermal transmissibility (FLXTHTR)" "made/${sector_base}.PRT"; then
    echo "check-flux-thermal-fault: the make_flux file has no FLXTHTR" >&2
    exit 1
fi

make_flux fault_make_flux_nogrid.FLUX --no-parent-grid
run_sector nogrid fault_make_flux_nogrid.FLUX
grep -q "4 boundary face(s) conduct" "nogrid/${sector_base}.PRT" || {
    echo "check-flux-thermal-fault: without the parent's grid the sector did not fill in FLXTHTR" \
         "on the expected faces" >&2
    grep "FLXTHTR" "nogrid/${sector_base}.PRT" >&2 || true
    exit 1
}

# The block temperatures at the chosen days, one line per day.
temps_at() {
    # shellcheck disable=SC2086
    "$summary_bin" "$1.SMSPEC" TIME $keys 2>/dev/null \
        | awk -v days="$days" 'BEGIN { n = split(days, d, " "); for (i = 1; i <= n; ++i) want[d[i]] = 1 }
                               $1 ~ /^[0-9.]+$/ && (($1 + 0) in want) { print }'
}

parent="$(temps_at "$parent_base")"

# How far the cell at the sealed connection cooled in the parent, so that the
# test is known to see the boundary at all.
cooling="$(echo "$parent" | awk 'NR == 1 { first = $3 } { last = $3 } END { print first - last }')"
awk -v c="$cooling" 'BEGIN { exit !(c > 10.0) }' || {
    echo "check-flux-thermal-fault: the parent's cell (3,1,3) cooled only ${cooling} C" >&2
    exit 1
}

# Largest temperature difference from the parent, or -1 when the runs do not
# both report every chosen day.
worst() {
    local ndays
    ndays="$(echo "$days" | wc -w)"
    paste -d ' ' <(echo "$parent") <(temps_at "$1") \
        | awk -v n="$ndays" 'BEGIN { w = -1 } NF != 6 || $1 != $4 { w = -1; bad = 1; exit }
                             { for (c = 2; c <= 3; ++c) { d = $c - $(c + 3); if (d < 0) d = -d; if (d > w) w = d } }
                             END { print (!bad && NR == n) ? w : -1 }'
}

dump_worst="$(worst "dump/${sector_base}")"
made_worst="$(worst "made/${sector_base}")"
nogrid_worst="$(worst "nogrid/${sector_base}")"
echo "check-flux-thermal-fault: cell (3,1,3) cooled ${cooling} C in the parent;" \
     "sector off by ${dump_worst} C (DUMPFLUX), ${made_worst} C (make_flux)," \
     "${nogrid_worst} C (make_flux --no-parent-grid)"

awk -v got="$dump_worst" 'BEGIN { exit !(got >= 0 && got < 0.001) }' || {
    echo "check-flux-thermal-fault: from the DUMPFLUX file the sector's block temperatures" \
         "are up to ${dump_worst} C off the parent's, expected below 0.001" >&2
    exit 1
}
awk -v got="$made_worst" 'BEGIN { exit !(got >= 0 && got < 0.005) }' || {
    echo "check-flux-thermal-fault: from the make_flux file the sector's block temperatures" \
         "are up to ${made_worst} C off the parent's, expected below 0.005" >&2
    exit 1
}
awk -v got="$nogrid_worst" 'BEGIN { exit !(got >= 0 && got < 0.1) }' || {
    echo "check-flux-thermal-fault: from the make_flux file without the parent's grid the" \
         "sector's block temperatures are up to ${nogrid_worst} C off the parent's, expected below 0.1" >&2
    exit 1
}
