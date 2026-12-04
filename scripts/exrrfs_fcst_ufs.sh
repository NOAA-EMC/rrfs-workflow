#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2153,SC2154,SC2034
#
# Run a cold-start forecast with the UFS Weather Model using the MPAS dynamical core
# and CCPP physics (UFS-MPAS, APP=ATMMPAS). Selected with FCST_MODEL=ufs_mpas.
#
# Inputs are the same ones the MPAS forecast uses (init.nc and lbc.*.nc produced by
# init_atmosphere_model.x in the ic/lbc tasks), adapted to what UFSATM expects:
#   - mesh + state + surface fields are read from ONE file (ic_filename), so the mesh
#     fields kept in ${MESH_NAME}.invariant.nc are appended to a copy of init.nc
#   - lateral boundaries come from atmos_model_nml:lbc_filename: by default ONE multi-record
#     file made by concatenating the hourly lbc.*.nc files along Time; with
#     UFS_LBC_FILE_LIST=true the list of hourly files itself (needs a UFSATM whose
#     lbc_filename accepts a list of files)
#   - MPAS and CCPP settings come from input.nml, run length/output times from
#     model_configure, and the ESMF/PIO layout from ufs.configure
#   - diag_phys.*.nc is written into the umbrella as diag.*.nc, and *.done markers are
#     created as files complete so downstream tasks can use their usual datadeps
#
declare -rx PS4='+${SECONDS}s $(basename ${BASH_SOURCE[0]:-${FUNCNAME[0]:-"Unknown"}})[${LINENO}]: '
set -x
cpreq=${cpreq:-cpreq}
prefix=${EXTRN_MDL_SOURCE%_NCO} # remove the trailing '_NCO' if any
cd "${DATA}" || exit 1
export OMP_NUM_THREADS=1
#
# ----------------------------------------------------------------------------------------
# settings
# ----------------------------------------------------------------------------------------
dt=${FCST_DT:-60}                     # dycore time step (s)
dt_dyn=${dt}
dt_atmos=${UFS_DT_ATMOS:-${dt}}       # physics time step (s); multiple of dt
substeps=${FCST_SUBSTEPS:-2}
radt=${FCST_RADT:-30}                 # radiation interval (min)
radt_sec=$(( 10#${radt} * 60 ))
ccpp_suite=${UFS_CCPP_SUITE:-MPAS_RRFSv2_alpha}
lsm_scheme=${LSM_SCHEME:-sf_ruc}
nsoillevels=${NSOIL_LEVELS:-9}
do_sppt=${DO_SPPT:-false}
do_sppt=".${do_sppt,,}."
ufs_debug=".${UFS_DEBUG:-false}."
ufs_debug=${ufs_debug,,}
blocksize=${UFS_BLOCKSIZE:-32}
pio_typename=${UFS_PIO_TYPENAME:-PNETCDF}
pio_netcdf_format=${UFS_PIO_NETCDF_FORMAT:-64BIT_DATA}  # CDF5, same as the MPAS streams
pio_num_iotasks=${NODES}
pio_stride=${PPN}
last_pet=$(( NTASKS - 1 ))

if (( 10#${dt_atmos} % 10#${dt_dyn} != 0 )); then
  echo "FATAL ERROR: UFS_DT_ATMOS (${dt_atmos}) must be a multiple of FCST_DT (${dt_dyn})"
  err_exit
fi
if (( radt_sec % 10#${dt_atmos} != 0 )); then
  echo "FATAL ERROR: FCST_RADT (${radt_sec}s) must be a multiple of the physics step (${dt_atmos}s)"
  err_exit
fi
if [[ "${lsm_scheme}" != "sf_ruc" ]]; then
  echo "FATAL ERROR: ${ccpp_suite} uses RUC LSM; LSM_SCHEME=${lsm_scheme} is not supported with FCST_MODEL=ufs_mpas"
  err_exit
fi
if [[ "${FCST_CONVECTION_SCHEME^^}" == "TRUE" ]]; then
  echo "WARNING: FCST_CONVECTION_SCHEME=true is ignored; convection is set by the CCPP suite (${ccpp_suite})"
fi
if [[ "${DO_CHEMISTRY^^}" == "TRUE" ]]; then
  echo "FATAL ERROR: DO_CHEMISTRY is not supported with FCST_MODEL=ufs_mpas"
  err_exit
fi
for cmd in ncks ncdump; do
  if ! command -v "${cmd}" > /dev/null; then
    echo "FATAL ERROR: ${cmd} not found; load nco/netcdf in the fcst task environment"
    err_exit
  fi
done
#
# find forecast length for this cycle
#
fcst_len_hrs_cycles=${FCST_LEN_HRS_CYCLES:-"01 01"}
fcst_len_hrs_thiscyc=$("${USHrrfs}/find_fcst_length.sh" "${fcst_len_hrs_cycles}" "${cyc}" )
fcst_len_hrs_thiscyc=$(( 10#${fcst_len_hrs_thiscyc} ))
echo "forecast length for this cycle is ${fcst_len_hrs_thiscyc}"
if (( fcst_len_hrs_thiscyc < 1 )); then
  echo "FATAL ERROR: FCST_MODEL=ufs_mpas needs a forecast length of at least 1h"
  err_exit
fi
#
# ----------------------------------------------------------------------------------------
# initial conditions: init.nc + invariant mesh fields -> ic.nc
# ----------------------------------------------------------------------------------------
if [[ ! -r "${UMBRELLA_PREP_IC_DATA}/init.nc" ]]; then
  echo "FATAL ERROR: ${UMBRELLA_PREP_IC_DATA}/init.nc not found."
  echo "FATAL ERROR: FCST_MODEL=ufs_mpas only supports cold starts (UFS-MPAS cannot read mpasout/restart files yet)."
  err_exit
fi
zeta_levels=${EXPDIR}/config/ZETA_LEVELS.txt
nlevel=$(wc -l < "${zeta_levels}")
invariant=${FIXrrfs}/${MESH_NAME}/${MESH_NAME}.invariant.nc_L${nlevel}_${prefix}
ic_filename=ic.nc
cp -L "${UMBRELLA_PREP_IC_DATA}/init.nc" "${ic_filename}" || err_exit

list_vars() { # list the variable names of a netCDF file, one per line
  ncdump -h "$1" | sed -n '/^variables:/,/^\(\/\/ global\|data:\)/p' | \
    sed -n 's/^\s*[a-z0-9]\+ \([A-Za-z0-9_]\+\)(.*;\s*$/\1/p' | sort -u
}
list_vars "${ic_filename}" > vars_init.txt
if [[ -r "${invariant}" ]]; then
  list_vars "${invariant}" > vars_invariant.txt
  missing=$(comm -13 vars_init.txt vars_invariant.txt | paste -sd,)
  if [[ -n "${missing}" ]]; then
    echo "appending invariant fields to ${ic_filename}: ${missing}"
    ncks -A -v "${missing}" "${invariant}" "${ic_filename}" || err_exit
  fi
else
  echo "WARNING: ${invariant} not found; assuming init.nc already carries the mesh fields"
fi
#
# check the fields UFSATM needs; it silently skips any variable it cannot find
#
list_vars "${ic_filename}" > vars_ic.txt
required="latCell lonCell latEdge lonEdge latVertex lonVertex xCell yCell zCell \
  nEdgesOnCell cellsOnCell edgesOnCell verticesOnCell cellsOnEdge verticesOnEdge \
  edgesOnEdge nEdgesOnEdge weightsOnEdge cellsOnVertex edgesOnVertex indexToCellID \
  areaCell dcEdge dvEdge angleEdge zgrid zz rdzw rdzu fzm fzp bdyMaskCell \
  u w theta rho rho_base theta_base qv xtime \
  ter xland landmask skintemp tmn tslb smois sh2o ivgtyp isltyp vegfra sst seaice xice"
missing=""
for v in ${required}; do
  grep -qx "${v}" vars_ic.txt || missing="${missing} ${v}"
done
if [[ -n "${missing}" ]]; then
  echo "FATAL ERROR: ${ic_filename} is missing fields required by UFS-MPAS:${missing}"
  err_exit
fi
#
# ----------------------------------------------------------------------------------------
# lateral boundary conditions: lbc.*.nc -> lbc.nc (one file, multiple Time records)
# ----------------------------------------------------------------------------------------
if [[ "${MESH_NAME}" == global* ]]; then
  regional=.false.
  lbc_filename_nml="'none'"
else
  regional=.true.
  lbc_filename=lbc.nc
  lbc_filename_nml="'${lbc_filename}'"
  lbc_interval=${LBC_INTERVAL:-3}
  lbc_files=()
  for fhr in $(seq 0 "$(( 10#${lbc_interval} ))" "${fcst_len_hrs_thiscyc}"); do
    CDATEp=$( ${NDATE} "${fhr}" "${CDATE}" )
    timestr=$(date -d "${CDATEp:0:8} ${CDATEp:8:2}" +%Y-%m-%d_%H.%M.%S)
    lbc_files+=("${UMBRELLA_PREP_LBC_DATA}/lbc.${timestr}.nc")
  done
  # the LBC window must cover the end of the forecast
  if (( fcst_len_hrs_thiscyc % 10#${lbc_interval} != 0 )); then
    CDATEp=$( ${NDATE} "$(( (fcst_len_hrs_thiscyc / 10#${lbc_interval} + 1) * 10#${lbc_interval} ))" "${CDATE}" )
    timestr=$(date -d "${CDATEp:0:8} ${CDATEp:8:2}" +%Y-%m-%d_%H.%M.%S)
    lbc_files+=("${UMBRELLA_PREP_LBC_DATA}/lbc.${timestr}.nc")
  fi
  for f in "${lbc_files[@]}"; do
    if [[ ! -s "${f}" ]]; then
      echo "FATAL ERROR: LBC file not found: ${f}"
      err_exit
    fi
  done
  if [[ "${UFS_LBC_FILE_LIST^^}" == "TRUE" ]]; then
    # UFSATM reads the hourly files directly: lbc_filename = 'lbc.<t0>.nc', 'lbc.<t1>.nc', ...
    lbc_filename_nml=""
    for f in "${lbc_files[@]}"; do
      ln -snf "${f}" .
      [[ -n "${lbc_filename_nml}" ]] && lbc_filename_nml+=$',\n                 '
      lbc_filename_nml+="'$(basename "${f}")'"
    done
  else
    if ! command -v ncrcat > /dev/null; then
      echo "FATAL ERROR: ncrcat not found; load nco or set UFS_LBC_FILE_LIST=true"
      err_exit
    fi
    ncrcat -O "${lbc_files[@]}" "${lbc_filename}" || err_exit
  fi
fi
#
# ----------------------------------------------------------------------------------------
# fix files
# ----------------------------------------------------------------------------------------
# lookup tables shared with the MPAS forecast (LANDUSE.TBL, GENPARM.TBL, TEMPO tables, ...)
ln -snf "${FIXrrfs}/physics/${PHYSICS_SUITE}"/* .
# CCPP fix files from the UFS regression-test input data
ufs_input=${UFS_INPUTDATA_ROOT}
if [[ ! -d "${ufs_input}/FV3_fix" ]]; then
  echo "FATAL ERROR: UFS_INPUTDATA_ROOT=${ufs_input} does not contain FV3_fix"
  err_exit
fi
find "${ufs_input}/FV3_fix" -maxdepth 1 -type f -exec ln -snf {} . \;     # radiation, photochemistry, co2monthlycyc
ln -snf "${ufs_input}/FV3_fix/fix_co2_proj"/* .                            # co2historicaldata_YYYY.txt (ico2=2)
for mm in 01 02 03 04 05 06 07 08 09 10 11 12; do                           # MERRA2 aerosol climatology (iaer=1011)
  ln -snf "${ufs_input}/FV3_input_data_INCCN_aeroclim/MERRA2_y14_24/merra2_1423_${mm}.nc" "aeroclim.m${mm}.nc"
done
luts=${ufs_input}/FV3_input_data_INCCN_aeroclim/aer_data/LUTS
ln -snf "${luts}/optics_BC.v1_3.dat"  optics_BC.dat
ln -snf "${luts}/optics_OC.v1_3.dat"  optics_OC.dat
ln -snf "${luts}/optics_DU.v15_3.dat" optics_DU.dat
ln -snf "${luts}/optics_SS.v3_3.dat"  optics_SS.dat
ln -snf "${luts}/optics_SU.v1_3.dat"  optics_SU.dat
ln -snf "${ufs_input}/FV3_input_data_TEMPO"/* .                             # TEMPO lookup tables (imp_physics=88)
# orography statistics for the GSL drag suite
oro_filename=ugwp_oro_data.nc
ln -snf "${FIXrrfs}/${MESH_NAME}/${MESH_NAME}.ugwp_oro_data.nc" "${oro_filename}"
# mesh decomposition
mkdir -p graphinfo
ln -snf "${FIXrrfs}/${MESH_NAME}"/graphinfo/* graphinfo/
if [[ ! -s "graphinfo/${MESH_NAME}.graph.info.part.${NTASKS}" ]]; then
  echo "FATAL ERROR: graphinfo/${MESH_NAME}.graph.info.part.${NTASKS} not found; NODES_FCST must match an available partition"
  err_exit
fi
# advected constituents
${cpreq} "${UFS_CONSTITUENTS_XML:-${PARMrrfs}/ufs_mpas/constituents.xml}" constituents.xml
# optional stream_list files (a missing file means "write every available field")
stream_list_history=none
stream_list_diag=none
stream_list_restart=none
if [[ -n "${UFS_STREAM_LIST_DIR}" ]]; then
  for s in output diag_phys restart; do
    if [[ -s "${UFS_STREAM_LIST_DIR}/stream_list.atmosphere.${s}" ]]; then
      ${cpreq} "${UFS_STREAM_LIST_DIR}/stream_list.atmosphere.${s}" .
    fi
  done
  [[ -s stream_list.atmosphere.output ]] && stream_list_history=stream_list.atmosphere.output
  [[ -s stream_list.atmosphere.diag_phys ]] && stream_list_diag=stream_list.atmosphere.diag_phys
  [[ -s stream_list.atmosphere.restart ]] && stream_list_restart=stream_list.atmosphere.restart
fi
#
# ----------------------------------------------------------------------------------------
# output times
# UFS-MPAS writes history/diag_phys at the forecast hours listed in output_fh, which
# always starts with 0 (f000). This needs a UFSATM that writes output before the first
# step; older builds never match hour 0, and the unmatched 0 blocks all later output.
# ----------------------------------------------------------------------------------------
history_interval=${HISTORY_INTERVAL:-1}
if [[ "${history_interval,,}" == "none" ]]; then
  output_hrs=("${fcst_len_hrs_thiscyc}")
else
  read -ra output_hrs <<< "$(seq "$(( 10#${history_interval%%:*} ))" "$(( 10#${history_interval%%:*} ))" "${fcst_len_hrs_thiscyc}" | paste -sd ' ')"
  if (( ${#output_hrs[@]} == 0 )); then
    output_hrs=("${fcst_len_hrs_thiscyc}")
  fi
fi
output_hrs=(0 "${output_hrs[@]}")
output_fh="${output_hrs[*]}"
restart_interval=${RESTART_INTERVAL:-none}
if [[ "${restart_interval,,}" == "none" ]]; then
  restart_fh=${fcst_len_hrs_thiscyc}  # UFSATM needs at least one restart time; write it at the end
else
  restart_fh=$(seq "$(( 10#${restart_interval%%:*} ))" "$(( 10#${restart_interval%%:*} ))" "${fcst_len_hrs_thiscyc}" | paste -sd ' ')
  [[ -z "${restart_fh}" ]] && restart_fh=${fcst_len_hrs_thiscyc}
fi
syear=${CDATE:0:4}
smonth=${CDATE:4:2}
sday=${CDATE:6:2}
shour=${CDATE:8:2}
fhzero=${UFS_FHZERO:-${history_interval%%:*}}
[[ "${fhzero,,}" == "none" ]] && fhzero=${fcst_len_hrs_thiscyc}
#
# ----------------------------------------------------------------------------------------
# generate input.nml, model_configure and ufs.configure on the fly
# ----------------------------------------------------------------------------------------
for f in input.nml model_configure ufs.configure; do
  file_content=$(< "${PARMrrfs}/ufs_mpas/${f}")
  eval "echo \"${file_content}\"" > "${f}"
done
#
# ----------------------------------------------------------------------------------------
# prelink output files to the umbrella directory
# history.<t>.nc   -> ${UMBRELLA_FCST_DATA}/history.<t>.nc
# diag_phys.<t>.nc -> ${UMBRELLA_FCST_DATA}/diag.<t>.nc   (name downstream tasks expect)
# ----------------------------------------------------------------------------------------
timestrs=()
for fhr in "${output_hrs[@]}"; do
  CDATEp=$( ${NDATE} "${fhr}" "${CDATE}" )
  timestr=$(date -d "${CDATEp:0:8} ${CDATEp:8:2}" +%Y-%m-%d_%H.%M.%S)
  timestrs+=("${timestr}")
  rm -f "${UMBRELLA_FCST_DATA}/history.${timestr}.nc"{,.done} "${UMBRELLA_FCST_DATA}/diag.${timestr}.nc"{,.done}
  ln -snf "${UMBRELLA_FCST_DATA}/history.${timestr}.nc" "history.${timestr}.nc"
  ln -snf "${UMBRELLA_FCST_DATA}/diag.${timestr}.nc" "diag_phys.${timestr}.nc"
done

mark_done() { # $1=timestr; touch .done markers for completed outputs at that time
  local t=$1
  for f in "history.${t}.nc" "diag.${t}.nc"; do
    if [[ -s "${UMBRELLA_FCST_DATA}/${f}" && ! -e "${UMBRELLA_FCST_DATA}/${f}.done" ]]; then
      touch "${UMBRELLA_FCST_DATA}/${f}.done"
      echo "$(date -u +%H:%M:%S) ${f} complete"
    fi
  done
}

watch_outputs() { # an output time is complete once the next output time has started
  local i n=${#timestrs[@]}
  local -a done_flags
  set +x  # keep the polling loop out of the job log
  while kill -0 "${model_pid}" 2> /dev/null; do
    for (( i=0; i < n-1; i++ )); do
      if [[ -z "${done_flags[i]}" && -e "${UMBRELLA_FCST_DATA}/history.${timestrs[i+1]}.nc" ]]; then
        mark_done "${timestrs[i]}"
        done_flags[i]=1
      fi
    done
    sleep 30
  done
}
#
# ----------------------------------------------------------------------------------------
# run UFS-MPAS
# ----------------------------------------------------------------------------------------
source prep_step
${cpreq} "${EXECrrfs}"/ufs_model.x .
${MPI_RUN_CMD} ./ufs_model.x &
model_pid=$!
watch_outputs &
watcher_pid=$!
wait "${model_pid}"
export err=$?
kill "${watcher_pid}" 2> /dev/null
wait "${watcher_pid}" 2> /dev/null
#
[[ -s ./mpas_out.log ]] && cat ./mpas_out.log
if [[ -s ./mpas_err.log ]]; then
  echo "--- mpas_err.log ---"
  cat ./mpas_err.log
fi
#
# UFSATM may "stop" with exit code 0 on fatal errors, so also check the outputs
#
num_missing=0
for t in "${timestrs[@]}"; do
  if [[ ! -s "${UMBRELLA_FCST_DATA}/history.${t}.nc" ]]; then
    echo "missing output: history.${t}.nc"
    num_missing=$(( num_missing + 1 ))
  fi
done
if (( err != 0 )) || (( num_missing > 0 )) || grep -q "CRITICAL ERROR" ./mpas_err.log 2> /dev/null; then
  echo "FATAL ERROR: UFS-MPAS forecast failed (exit code ${err}, ${num_missing} missing history files)"
  err=1
  err_chk
fi
for t in "${timestrs[@]}"; do
  mark_done "${t}"
done
#
# save logs and run-time configuration
#
outdir=${COMOUT}/fcst/${WGF}${MEMDIR}
for f in mpas_out.log input.nml model_configure ufs.configure constituents.xml; do
  [[ -e "${DATA}/${f}" ]] && cp "${DATA}/${f}" "${outdir}/"
done
if [[ -n "${MPASOUT_SAVE2COM_HRS}" ]]; then
  echo "WARNING: MPASOUT_SAVE2COM_HRS is ignored; UFS-MPAS does not write mpasout files"
fi
exit 0
