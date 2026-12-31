#!/bin/bash
set -x

source "${FIXrrfs}"/workflow/"${WGF}"/workflow.conf

# The restart written one time step after initialization is named by its valid time, so DT_ATMOS
# has to carry into minutes: "00${DT_ATMOS}" is only correct while the step is under 60 s. Gives
# 0036 for the 36 s NA step, exactly as before, and 0115 for a 75 s step rather than an invalid 0075.
dt_mmss=$( printf "%02d%02d" $(( ${DT_ATMOS:-36} / 60 )) $(( ${DT_ATMOS:-36} % 60 )) )

#
#-----------------------------------------------------------------------
#
# Source the variable definitions file and the bash utility functions.
#
#-----------------------------------------------------------------------
#
. "${USHrrfs}"/source_util_funcs.sh
#
#-----------------------------------------------------------------------
#
# Get the full path to the file in which this script/function is located
# (scrfunc_fp), the name of that file (scrfunc_fn), and the directory in
# which the file is located (scrfunc_dir).
#
#-----------------------------------------------------------------------
#
scrfunc_fp=$( readlink -f "${BASH_SOURCE[0]}" )
scrfunc_fn=$( basename "${scrfunc_fp}" )
scrfunc_dir=$( dirname "${scrfunc_fp}" )
#
#-----------------------------------------------------------------------
#
# Print message indicating entry into script.
#
#-----------------------------------------------------------------------
#
print_info_msg "
========================================================================
Entering script:  \"${scrfunc_fn}\"
In directory:     \"${scrfunc_dir}\"

This is the ex-script for the task that saves restart files to nwges.
========================================================================"
#
#-----------------------------------------------------------------------
#
# Get the cycle date and hour (in formats of yyyymmdd and hh, respectively)
# from CDATE.
#
#-----------------------------------------------------------------------
#
yyyymmdd=${CDATE:0:8}
hh=${CDATE:8:2}
fhr=${FHR:-000}

save_time=$(${NDATE} "${fhr}" "${yyyymmdd}""${hh}")
save_yyyy=${save_time:0:4}
save_mm=${save_time:4:2}
save_dd=${save_time:6:2}
save_hh=${save_time:8:2}
#cdate_crnt_fhr=$( date --utc --date "${yyyymmdd} ${hh} UTC" "+%Y%m%d%H" )
export CYCLE_DIR="${DATAROOT}/${RUN}/${WGF}/${PDY}${cyc}"
#
#-----------------------------------------------------------------------
#
# Determine early exit for running blending vs 1 time step ensinit.
#
#-----------------------------------------------------------------------
#
run_blending=${COMOUT}/run_blending
run_ensinit=${COMOUT}/run_ensinit
if [[ ${CYCLE_SUBTYPE} == "ensinit" && -e ${run_blending} ]]; then
   echo "clean exit ensinit, blending used instead of ensinit."
   exit 0
fi
#-----------------------------------------------------------------------
#
# Let save the restart files if needed before run post.
# This part will copy or move restart files matching the forecast hour
# this post will process to the nwges directory. The nwges is used to
# stage the restart files for a long time.
#-----------------------------------------------------------------------
#
filelist="fv_core.res.nc coupler.res"
filelistn="fv_core.res.tile1.nc fv_srf_wnd.res.tile1.nc fv_tracer.res.tile1.nc phy_data.nc sfc_data.nc"
filelistcold="gfs_data.tile7.halo0.nc sfc_data.tile7.halo0.nc"
n_iolayouty=$((IO_LAYOUT_Y-1))
list_iolayout=$(seq 0 ${n_iolayouty})

if [ "${CYCLE_SUBTYPE}" = "ensinit" ]; then
  restart_prefix=${save_yyyy}${save_mm}${save_dd}.${save_hh}${dt_mmss}
else
  restart_prefix=${save_yyyy}${save_mm}${save_dd}.${save_hh}0000
fi

if_save_input=FALSE

copy_gfs_ctrl=TRUE
if [ "${WGF}" = "enkf" ]; then
  if [[ $((10#${cyc} % 2)) -eq 0 ]] && [ "${FHR}" != "001" ]; then
    copy_gfs_ctrl=FALSE
  fi
elif [ "${WGF}" = "det" ]; then
  if [ "${FHR}" != "001" ]; then
    copy_gfs_ctrl=FALSE
  fi
fi
if [[ ${copy_gfs_ctrl} = TRUE ]]; then
  if [ -s "${umbrella_forecast_data}"/INPUT/gfs_ctrl.nc ]; then
    cpreq "${umbrella_forecast_data}"/INPUT/gfs_ctrl.nc "${COMOUT}"/INPUT
    if_save_input=TRUE
  fi
fi

restart_source_files="phy_data.nc fv_tracer.res.tile1.nc fv_core.res.tile1.nc fv_diag.res.tile1.nc sfc_data.nc fv_srf_wnd.res.tile1.nc fv_core.res.nc coupler.res"
# FV3 writes log.atm after history output, then writes coupler.res after restart output.
# Deterministic retro saves can start on the first signal. Require the second as well.
det_retro=NO
if [[ ${RETRO:-NO} == YES && ${WGF} == det && ${CYCLE_TYPE} == prod ]]; then
  det_retro=YES
fi
if [[ $det_retro == YES || ( ${RETRO:-NO} == YES && " ${RESTART_HRS:-} " == *" $((10#${fhr})) "* ) ]]; then
  ic=0
  while true; do
    missing=""
    for restart_source_file in ${restart_source_files}; do
      [ -s "${shared_forecast_restart_data}/${restart_prefix}.${restart_source_file}" ] || missing="${missing} ${restart_source_file}"
    done
    if [[ $det_retro == YES && -z $missing ]]; then
      # The third record is the current model time, including at UTC date rollover.
      if ! awk -v expected="${save_time}0000" '
        NR == 3 && NF >= 6 { valid = (sprintf("%04d%02d%02d%02d%02d%02d", $1,$2,$3,$4,$5,$6) == expected) }
        END { exit !valid }
      ' "${shared_forecast_restart_data}/${restart_prefix}.coupler.res"; then
        missing=" valid coupler.res for ${save_time}"
      fi
    fi
    [ -z "${missing}" ] && break
    if (( ic >= 60 )); then
      if [[ $det_retro == YES ]]; then
        echo "Timed out waiting for ${restart_prefix} restart files:${missing}" >&2
        exit 1
      fi
      break
    fi
    print_info_msg "${VERBOSE}" "waiting for restart files:${missing}"
    ic=$((ic + 1))
    sleep 15
  done
fi

if [ -r "${shared_forecast_restart_data}/${restart_prefix}.coupler.res" ]; then
  #
  #-----------------------------------------------------------------------
  #
  # If EnVar needs flash extent density field in control member, add it
  #
  #-----------------------------------------------------------------------
  #
  if [[ ${DO_GLM_FED_DA} = TRUE && ${DO_ENSEMBLE} != TRUE ]]; then
    export restart_prefix=${restart_prefix}
    export PREP_MODEL=2
    ncap2 -O -v -s 'flash_extent_density=ref_f3d' "${shared_forecast_restart_data}"/"${restart_prefix}".phy_data.nc "${shared_forecast_restart_data}"/"${restart_prefix}".tmp.nc
    python -u "${HOMErrfs}"/ush/process_lightning.py
    ncks -A -C -v flash_extent_density "${shared_forecast_restart_data}"/"${restart_prefix}".tmp.nc "${shared_forecast_restart_data}"/"${restart_prefix}".phy_data.nc
    rm -f "${shared_forecast_restart_data}"/"${restart_prefix}".tmp.nc
  fi
  #
  #-----------------------------------------------------------------------
  #
  # If EnVar will need flash extent density field in ensembles, add it
  #
  #-----------------------------------------------------------------------
  #
  if [[ ${DO_ENSEMBLE} = TRUE && ${fhr} -eq 1 && ${PREP_MODEL_FOR_FED} = TRUE ]]; then
    export restart_prefix=${restart_prefix}
    export PREP_MODEL=2

    ncap2 -O -v -s 'flash_extent_density=ref_f3d' "${shared_forecast_restart_data}"/"${restart_prefix}".phy_data.nc "${shared_forecast_restart_data}"/"${restart_prefix}".tmp.nc
    python -u "${HOMErrfs}"/ush/process_lightning.py
    ncks -A -C -v flash_extent_density "${shared_forecast_restart_data}"/"${restart_prefix}".tmp.nc "${shared_forecast_restart_data}"/"${restart_prefix}".phy_data.nc
    rm "${shared_forecast_restart_data}"/"${restart_prefix}".tmp.nc
  fi
  #
  #-----------------------------------------------------------------------
  #
  # Back to our regularly scheduled programming
  #
  #-----------------------------------------------------------------------
  #
  for restart_source_file in ${restart_source_files}; do
    if ! cpreq "${shared_forecast_restart_data}/${restart_prefix}.${restart_source_file}" "${COMOUT}/RESTART"; then
      if [[ $det_retro == YES ]]; then
        echo "Failed to copy ${restart_prefix}.${restart_source_file}" >&2
        exit 1
      fi
    fi
  done
  echo " ${fhr} forecast from ${yyyymmdd}${hh} is ready " #> ${COMOUT}/RESTART/restart_done_f${fhr}
elif [[ $det_retro == YES ]]; then
  echo "Missing or unreadable ${restart_prefix}.coupler.res" >&2
  exit 1
else
  echo "This forecast hour does not need to save restart: ${yyyymmdd}${hh}f${fhr}"
fi
#
#-----------------------------------------------------------------------
# save surface data
#-----------------------------------------------------------------------
#
if [ "${CYCLE_TYPE}" = "prod" ] && [ "${CYCLE_SUBTYPE}" = "control" ]; then
  if [ "${IO_LAYOUT_Y}" = "1" ]; then
    cpreq "${COMOUT}"/RESTART/"${restart_prefix}".sfc_data.nc "${SURFACE_DIR}"/surface."${PDY}"/"${restart_prefix}".sfc_data.nc."${CDATE}"
  else
    for ii in ${list_iolayout}
    do
      iii=$(printf %4.4i "${ii}")
      cpreq "${COMOUT}"/RESTART/"${restart_prefix}".sfc_data.nc."${iii}" "${SURFACE_DIR}"/surface."${PDY}"/"${restart_prefix}".sfc_data.nc."${CDATE}"."${iii}"
    done
  fi
fi
#
#-----------------------------------------------------------------------
# save input
#-----------------------------------------------------------------------
#
if [ "${if_save_input}" = TRUE ]; then
  if [ "${DO_SAVE_INPUT}" = TRUE ]; then
    if [ -r "${umbrella_forecast_data}"/INPUT/coupler.res ]; then  # warm start
      if [ "${IO_LAYOUT_Y}" = "1" ]; then
        [[ -f ${umbrella_forecast_data}/INPUT/fv_diag.res.tile1.nc ]]&& cpreq "${umbrella_forecast_data}"/INPUT/fv_diag.res.tile1.nc "${COMOUT}"/INPUT
        for file in ${filelistn}; do
          cpreq "${umbrella_forecast_data}"/INPUT/"${file}" "${COMOUT}"/INPUT/"${file}"
        done
      else
        for file in ${filelistn}; do
          for ii in ${list_iolayout}
          do
            iii=$(printf %4.4i "${ii}")
           cpreq "${umbrella_forecast_data}"/INPUT/"${file}"."${iii}" "${COMOUT}"/INPUT/"${file}"."${iii}"
          done
        done
      fi
      for file in ${filelist}; do
        cpreq "${umbrella_forecast_data}"/INPUT/"${file}" "${COMOUT}"/INPUT/"${file}"
      done
    else  # cold start
      for file in ${filelistcold}; do
        cpreq "${umbrella_forecast_data}"/INPUT/"${file}" "${COMOUT}"/INPUT/"${file}"
      done
    fi
  fi
fi
#
#-----------------------------------------------------------------------
#
# Print message indicating successful completion of script.
#
#-----------------------------------------------------------------------
#
print_info_msg "
========================================================================
save restart for forecast hour ${fhr} completed successfully.

Exiting script:  \"${scrfunc_fn}\"
In directory:    \"${scrfunc_dir}\"
========================================================================"
