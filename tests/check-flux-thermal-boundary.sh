#!/usr/bin/env bash
set -euo pipefail

# A thermal sector has to see its parent's temperature across the boundary:
# in the fluid flowing in, and in the conduction to the exterior cell. Here
# cold water is injected outside the sector and crosses into it, so the
# sector's boundary cell (6,5,3) cools by tens of degrees.
#
# From a DUMPFLUX file, which carries the exterior temperature (FLXTEMP) and
# the parent's thermal transmissibility (FLXTHTR), and with both runs taking
# the same steps, the sector reproduces the parent's block temperatures.
# Without FLXTEMP the boundary is held at the initial 90 C and the sector stays
# tens of degrees too warm.
#
# A make_flux file has FLXTEMP, and FLXTHTR from the parent's grid, but records
# only where the parent wrote restarts, so there the sector follows the parent
# to within the interpolation between them.
#
# A sector taking 30-day steps through the DUMPFLUX file's 2-day records needs
# the state at the end of each step, from the record covering that end, not the
# one covering its start: that would impose the boundary as it was a few days
# into the step, and leave the sector 10 C and more too warm. What remains is
# the error of the long steps themselves.

flow_bin="$1"
make_flux_bin="$2"
summary_bin="$3"
parent_deck="$4"
sector_deck="$5"

# The same with the sequential temperature model (TEMP) instead of THERMAL,
# but for the 30-day steps: the record they need does not depend on the
# energy model, and the error of long steps is larger for TEMP's splitting.
long_steps=1
if [[ "${6:-}" == "TEMP" ]]; then
    long_steps=0
    mkdir -p temp_decks
    for deck in "$parent_deck" "$sector_deck"; do
        sed 's/^THERMAL$/TEMP/' "$deck" > "temp_decks/$(basename "$deck")"
    done
    parent_deck="$(pwd)/temp_decks/$(basename "$parent_deck")"
    sector_deck="$(pwd)/temp_decks/$(basename "$sector_deck")"
fi

parent_base="$(basename "$parent_deck" .DATA)"
sector_base="$(basename "$sector_deck" .DATA)"
keys="BTEMP:6,5,3 BTEMP:7,5,3 BTEMP:10,5,3"
days="30 60 90 120 150 180"

cp "$parent_deck" "${parent_base}.DATA"
"$flow_bin" "${parent_base}.DATA" --output-dir="$(pwd)" \
            --solver-max-time-step-in-days=2 > thermal_parent.log 2>&1
grep -q "End of simulation" thermal_parent.log

run_sector() {
    local dir="$1" flux="$2" maxdt="${3:-2}"
    rm -rf "$dir"
    mkdir -p "$dir"
    cp "$sector_deck" "${dir}/${sector_base}.DATA"
    cp "$flux" "${dir}/${parent_base}.FLUX"
    (cd "$dir" && "$flow_bin" "${sector_base}.DATA" --output-dir=. \
                              --solver-max-time-step-in-days="$maxdt" > use.log 2>&1) || {
        echo "check-flux-thermal-boundary: reduced run in ${dir} failed" >&2
        tail -20 "${dir}/use.log" >&2
        exit 1
    }
}

run_sector dump "${parent_base}.FLUX"
if (( long_steps )); then
    run_sector long "${parent_base}.FLUX" 30
fi

# make_flux needs the region as a FLUXNUM file: I 6-15 of 20, every row.
{
    echo "FLUXNUM"
    for _ in $(seq 50); do echo "5*0 10*1 5*0"; done
    echo "/"
} > thermal_sector.grdecl
"$make_flux_bin" --parent="$parent_base" --fluxnum=thermal_sector.grdecl \
                 --regions=1 --output=thermal_make_flux.FLUX > thermal_make_flux.log 2>&1 || {
    echo "check-flux-thermal-boundary: make_flux failed" >&2
    cat thermal_make_flux.log >&2
    exit 1
}
run_sector made thermal_make_flux.FLUX
if grep -q "no thermal transmissibility (FLXTHTR)" "made/${sector_base}.PRT"; then
    echo "check-flux-thermal-boundary: the make_flux file has no FLXTHTR" >&2
    exit 1
fi

# The block temperatures at the chosen days, one line per day.
temps_at() {
    # shellcheck disable=SC2086
    "$summary_bin" "$1.SMSPEC" TIME $keys 2>/dev/null \
        | awk -v days="$days" 'BEGIN { n = split(days, d, " "); for (i = 1; i <= n; ++i) want[d[i]] = 1 }
                               $1 ~ /^[0-9.]+$/ && (($1 + 0) in want) { print }'
}

parent="$(temps_at "$parent_base")"

# How far the boundary cell cooled in the parent, so that the test is known
# to exercise the boundary at all.
cooling="$(echo "$parent" | awk 'NR == 1 { first = $2 } { last = $2 } END { print first - last }')"
awk -v c="$cooling" 'BEGIN { exit !(c > 10.0) }' || {
    echo "check-flux-thermal-boundary: the parent's boundary cell cooled only ${cooling} C" >&2
    exit 1
}

# Largest temperature difference from the parent, or -1 when the runs do not
# both report every chosen day.
worst() {
    local ndays
    ndays="$(echo "$days" | wc -w)"
    paste -d ' ' <(echo "$parent") <(temps_at "$1") \
        | awk -v n="$ndays" 'BEGIN { w = -1 } NF != 8 || $1 != $5 { w = -1; bad = 1; exit }
                             { for (c = 2; c <= 4; ++c) { d = $c - $(c + 4); if (d < 0) d = -d; if (d > w) w = d } }
                             END { print (!bad && NR == n) ? w : -1 }'
}

dump_worst="$(worst "dump/${sector_base}")"
made_worst="$(worst "made/${sector_base}")"
long_worst=0
long_report="not run with 30-day steps"
if (( long_steps )); then
    long_worst="$(worst "long/${sector_base}")"
    long_report="${long_worst} C (DUMPFLUX, 30-day steps)"
fi
echo "check-flux-thermal-boundary: boundary cell cooled ${cooling} C in the parent;" \
     "sector off by ${dump_worst} C (DUMPFLUX), ${made_worst} C (make_flux), ${long_report}"

awk -v got="$dump_worst" 'BEGIN { exit !(got >= 0 && got < 0.05) }' || {
    echo "check-flux-thermal-boundary: from the DUMPFLUX file the sector's block temperatures" \
         "are up to ${dump_worst} C off the parent's, expected below 0.05" >&2
    exit 1
}
awk -v got="$made_worst" 'BEGIN { exit !(got >= 0 && got < 1.5) }' || {
    echo "check-flux-thermal-boundary: from the make_flux file the sector's block temperatures" \
         "are up to ${made_worst} C off the parent's, expected below 1.5" >&2
    exit 1
}
awk -v got="$long_worst" 'BEGIN { exit !(got >= 0 && got < 7.0) }' || {
    echo "check-flux-thermal-boundary: with 30-day steps the sector's block temperatures" \
         "are up to ${long_worst} C off the parent's, expected below 7" >&2
    exit 1
}
