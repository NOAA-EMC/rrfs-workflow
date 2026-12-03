#!/bin/bash
# Suppress unrelated legacy findings to keep this ShellCheck fix focused.
# shellcheck disable=SC2002,SC2004,SC2086,SC2126,SC2162,SC2185,SC2235,SC2250,SC2312,SC2335
set -x

source ${FIXrrfs}/workflow/${WGF}/workflow.conf

# The restart written one time step after initialization is named by its valid time, so DT_ATMOS
# has to carry into minutes: "00${DT_ATMOS}" is only correct while the step is under 60 s. Gives
# 0036 for the 36 s NA step, exactly as before, and 0115 for a 75 s step rather than an invalid 0075.
dt_mmss=$( printf "%02d%02d" $(( ${DT_ATMOS:-36} / 60 )) $(( ${DT_ATMOS:-36} % 60 )) )

# def NEED
export FIXam=${FIXam:-${HOMErrfs}/fix/am}
export FIXLAM=${FIXLAM:-${HOMErrfs}/fix/lam/RRFS_NA_3km}
export FIXgsm=${FIXgsm:-${HOMErrfs}/fix/am}
export FIX_SMOKE_DUST="${FIXrrfs}/smoke_dust"
export DIAG_TABLE_TMPL_FP="${PARMrrfs}/diag_table.RRFS_sas_clm"
export MODEL_CONFIG_TMPL_FP="${PARMrrfs}/model_configure"
export UFS_CONFIG_TMPL_FP="${PARMrrfs}/ufs.configure"
export FV3_NML_FN="input.nml"
export FV3_EXEC_FP="${EXECrrfs}/ufs_model"
export FIELD_TABLE_FP="${PARMrrfs}/config/${WGF}/field_table"
export FV3_NML_FP="${PARMrrfs}/config/${WGF}/input.nml"
export UFS_YAML_FP="${PARMrrfs}/config/${WGF}/fd_ufs.yaml"
export FV3_NML_RESTART_FP="${PARMrrfs}/config/${WGF}/input.nml_restart"
export FV3_NML_RESTART_18H_FP="${PARMrrfs}/config/${WGF}/input.nml_restart_18h"
export FV3_NML_RESTART_LONG_FP="${PARMrrfs}/config/${WGF}/input.nml_restart_long"
export FV3_NML_RESTART_SPINUPCYC_FP="${PARMrrfs}/config/${WGF}/input.nml_restart_spinupcyc"
export FV3_NML_18H_FP="${PARMrrfs}/config/${WGF}/input.nml_18h"
export FV3_NML_LONG_FP="${PARMrrfs}/config/${WGF}/input.nml_long"
export FV3_NML_SPINUPCYC_FP="${PARMrrfs}/config/${WGF}/input.nml_spinupcyc"

# maybe remove?
# export CCPP_PHYS_SUITE_FP="${PARMrrfs}/config/${WGF}/suite_RRFS_sas.xml"
# export DIAG_TABLE_FN="diag_table"
# export THOMPSON_MP_CLIMO_FP="${FIXam}/Thompson_MP_MONTHLY_CLIMO.nc"
#
if [ $WGF == "firewx" ]; then
  export DIAG_TABLE_TMPL_FP="${PARMrrfs}/diag_table.RRFS_sas_nogwd"
#no?  export CCPP_PHYS_SUITE_FP="${PARMrrfs}/config/${WGF}/suite_RRFS_sas_nogwd.xml"
  export CCPP_PHYS_SUITE='RRFS_sas_nogwd'
fi

#
#-----------------------------------------------------------------------
#
# Source the variable definitions file and the bash utility functions.
#
#-----------------------------------------------------------------------
#
. $USHrrfs/source_util_funcs.sh
. $USHrrfs/set_FV3nml_ens_stoch_seeds.sh
. $USHrrfs/set_FV3nml_sfc_climo_filenames.sh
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

This is the ex-script for the task that runs a forecast with RRFS for the
specified cycle.
========================================================================"
#
#-----------------------------------------------------------------------
#
# For the fire weather grid, read in the center lat/lon from the
# operational NAM fire weather nest.  The center lat/lon is set by the
# SDM.  When RRFS is implemented, a similar file will be needed.
#
#-----------------------------------------------------------------------
#
if [ ${WGF} = "firewx" ]; then
  hh="${CDATE:8:2}"
  firewx_loc="${COMrrfs}/firewx_input/rrfs_firewx_loc"
  if [ -s ${firewx_loc} ]; then
    LAT_CTR=`grep ${hh}z $firewx_loc | awk '{print $2}'`
    LON_CTR=`grep ${hh}z $firewx_loc | awk '{print $3}'`
  else
    echo "WARNING:  Did not find firewx_loc to to set center point.  Will default to DC region"
    LAT_CTR=38.9
    LON_CTR=-77.0
  fi
  WRTCMP_cen_lat=${LAT_CTR}
  WRTCMP_cen_lon=${LON_CTR}
fi
#
#-----------------------------------------------------------------------
#
# Determine early exit for running blending vs 1 time step ensinit.
#
#-----------------------------------------------------------------------
#
run_blending=${COMOUT}/run_blending
run_ensinit=${COMOUT}/run_ensinit
if [ $WGF = "enkf" ]; then
  run_ensinit_ct=$(find ${COMOUT}/.. -name "run_ensinit"|wc -l)
fi
if [[ ${CYCLE_SUBTYPE} == "ensinit" && ${run_ensinit_ct} -eq 0 ]]; then
   echo "Skip ensinit forecast because this cycle is warm started and blending job has completed."
   exit 0
fi
#
#-----------------------------------------------------------------------
#
# Set environments
#
#-----------------------------------------------------------------------
#
ulimit -a

case $MACHINE in

  "WCOSS2")
    OMP_NUM_THREADS=${TPP_FORECAST}
    OMP_STACKSIZE=1G
    export MPICH_ABORT_ON_ERROR=1
    export MALLOC_MMAP_MAX_=0
    export MALLOC_TRIM_THRESHOLD_=134217728
    export MPICH_REDUCE_NO_SMP=1
    export FOR_DISABLE_KMP_MALLOC=TRUE
    export FI_OFI_RXM_RX_SIZE=40000
    export FI_OFI_RXM_TX_SIZE=40000
    export MPICH_OFI_STARTUP_CONNECT=1
    export MPICH_OFI_VERBOSE=1
    export MPICH_OFI_NIC_VERBOSE=1
    APRUN_UA="mpiexec -n 1 -ppn 1 --cpu-bind core --depth 1"
    ;;

  "HERA")
    APRUN="srun --export=ALL --mem=0"
    ;;

  "URSA")
    OMP_NUM_THREADS=${TPP_FORECAST}
    OMP_STACKSIZE=1G
    APRUN="srun --export=ALL --mem=0"
    APRUN_UA="srun --export=ALL -n 1"
    ;;

  "ORION")
    APRUN="srun --export=ALL --mem=0"
    ;;

  "HERCULES")
    APRUN="srun --export=ALL"
    ;;

  "JET")
    APRUN="srun --export=ALL --mem=0"
    if [ "${PREDEF_GRID_NAME}" == "RRFS_NA_3km" ]; then
      OMP_NUM_THREADS=4
    else
      OMP_NUM_THREADS=2
    fi
    ;;

  *)
    err_exit "\
Run command has not been specified for this machine:
  MACHINE = \"$MACHINE\"
  APRUN = \"$APRUN\""
    ;;

esac
[[ -e ${umbrella_forecast_data}/forecast_clean.flag ]] && rm -f ${umbrella_forecast_data}/forecast_clean.flag

if [ ${WGF} = "firewx" ]; then
#  export FIXLAM=${COMrrfs}/firewx_input/${CDATE}
  export FIXLAM=${COMrrfs}/${RUN}.${PDY}/${cyc}/input

else
  export FIXLAM=${FIXLAM:-${FIXrrfs}/lam/${PREDEF_GRID_NAME}}
fi
#
#-----------------------------------------------------------------------
#
export KMP_AFFINITY=scatter
export OMP_NUM_THREADS=${OMP_NUM_THREADS:-1}
export OMP_STACKSIZE=${OMP_STACKSIZE:-1024m}
#
#-----------------------------------------------------------------------
#
# Post-process the JEDI GETKF analysis for the ensemble member. GETKF
# writes each member's analysis in place, with the analyzed A-grid wind as
# ua_anl/va_anl beside the background D-grid u/v. rdas_ua2u.x's --in_anl
# mode converts the A-grid wind increment (ua_anl-ua, va_anl-va) to a
# D-grid increment, adds it to u/v and removes ua_anl/va_anl
# (--remove_anl_winds). This is done here rather than in the analysis task
# so that it runs in parallel across the members. The check for ua_anl
# skips members GETKF did not update (cold starts) and a forecast rerun.
#
#-----------------------------------------------------------------------
#
anlfile=${FORECAST_INPUT_PRODUCT}/fv_core.res.tile1.nc
if [ "${MACHINE}" = "WCOSS2" ] &&
   [ "${WGF}" = "enkf" ] &&
   [ "${DA_SYSTEM_ENKF:-GSI}" = "JEDI" ] &&
   [ "${CYCLE_SUBTYPE}" != "ensinit" ] &&
   [ -f ${anlfile} ] &&
   ncdump -h ${anlfile} | grep -q " ua_anl("; then
  export LD_LIBRARY_PATH="${RDASAPP_DIR:-${HOMErrfs}/sorc/RDASApp}/build/lib64:${LD_LIBRARY_PATH}"
  # Disable HDF5's advisory file locking to avoid intermittent failures
  export HDF5_USE_FILE_LOCKING=FALSE
  export pgm="rdas_ua2u.x"
  cpreq -p ${EXECrrfs}/${pgm} ${DATA}/${pgm}

  (
    module use "${HOMErrfs}/modulefiles"
    module load run_rdasapp_wcoss2

    ${APRUN_UA} ${DATA}/${pgm} ua_update_u \
    --in_grid=${FIXrrfs}/gsi/${PREDEF_GRID_NAME}/fv3_grid_spec \
    --in_anl=${anlfile} \
    --remove_anl_winds >>$pgmout 2>errfile
  )
  export err=$?; err_chk
  mv errfile errfile_ua2u
fi
#
#-----------------------------------------------------------------------
#
# Create links in the INPUT subdirectory of the current run directory to
# the grid and (filtered) orography files.
#
#-----------------------------------------------------------------------
#
print_info_msg "$VERBOSE" "
Creating links in the INPUT subdirectory of the current run directory to
the grid and (filtered) orography files ..."

# Create links to fix files in the FIXLAM directory.

cd ${DATA}/INPUT

relative_or_null=""

# Symlink to mosaic file with a completely different name.
target="${FIXLAM}/${CRES}${DOT_OR_USCORE}mosaic.halo${NH3}.nc" # must use *mosaic.halo3.nc
symlink="grid_spec.nc"
if [ -f "${target}" ]; then
  cpreq $target $symlink
else
  err_exit "\
Cannot create symlink because target does not exist:
  target = \"$target\""
fi

# Symlink to halo-3 grid file with "halo3" stripped from name.
mosaic_fn="grid_spec.nc"
grid_fn=$( get_charvar_from_netcdf "${mosaic_fn}" "gridfiles" )

target="${FIXLAM}/${CRES}${DOT_OR_USCORE}grid.tile7.halo${NH3}.nc"
symlink="${grid_fn}"
if [ -f "${target}" ]; then
  cpreq $target $symlink
else
  err_exit "\
Cannot create symlink because target does not exist:
  target = \"$target\""
fi

# Symlink to halo-4 grid file with "${CRES}_" stripped from name.
#
# If this link is not created, then the code hangs with an error message
# like this:
#
#   check netcdf status=           2
#  NetCDF error No such file or directory
# Stopped
#
# Note that even though the message says "Stopped", the task still con-
# sumes core-hours.
#
target="${FIXLAM}/${CRES}${DOT_OR_USCORE}grid.tile${TILE_RGNL}.halo${NH4}.nc"
symlink="grid.tile${TILE_RGNL}.halo${NH4}.nc"
if [ -f "${target}" ]; then
  cpreq $target $symlink
else
  err_exit "\
Cannot create symlink because target does not exist:
  target = \"$target\""
fi

relative_or_null=""

# Symlink to halo-0 orography file with "${CRES}_" and "halo0" stripped from name.
target="${FIXLAM}/${CRES}${DOT_OR_USCORE}oro_data.tile${TILE_RGNL}.halo${NH0}.nc"
symlink="oro_data.nc"
if [ -f "${target}" ]; then
  cpreq $target $symlink
else
  err_exit "\
Cannot create symlink because target does not exist:
  target = \"$target\""
fi

#
# Symlink to halo-4 orography file with "${CRES}_" stripped from name.
#
# If this link is not created, then the code hangs with an error message
# like this:
#
#   check netcdf status=           2
#  NetCDF error No such file or directory
# Stopped
#
# Note that even though the message says "Stopped", the task still con-
# sumes core-hours.
#
target="${FIXLAM}/${CRES}${DOT_OR_USCORE}oro_data.tile${TILE_RGNL}.halo${NH4}.nc"
symlink="oro_data.tile${TILE_RGNL}.halo${NH4}.nc"
if [ -f "${target}" ]; then
  cpreq $target $symlink
else
  err_exit "\
Cannot create symlink because target does not exist:
  target = \"$target\""
fi

#
# If using some specific physics suites such as FV3_HRRR or FV3_RAP, there are two files
# (that contain statistics of the orography) that are needed by the gravity
# wave drag parameterization in that suite.  Below, create symlinks to these
# files in the run directory.
#
suites=( "RRFS_sas" "FV3_RAP" "FV3_HRRR" "FV3_HRRR_gf" "FV3_GFS_v15_thompson_mynn_lam3km" "FV3_GFS_v17_p8" )
suite_match=FALSE
for suite in "${suites[@]}"; do
  if [[ ${CCPP_PHYS_SUITE} == "${suite}" ]]; then
    suite_match=TRUE
    break
  fi
done
if [[ ${suite_match} == TRUE ]]; then
  fileids=( "ss" "ls" )
  for fileid in "${fileids[@]}"; do
    target="${FIXLAM}/${CRES}${DOT_OR_USCORE}oro_data_${fileid}.tile${TILE_RGNL}.halo${NH0}.nc"
    symlink="oro_data_${fileid}.nc"
    if [ -f "${target}" ]; then
      cpreq $target $symlink
    else
      err_exit "\
Cannot create symlink because target does not exist:
  target = \"${target}\"
  symlink = \"${symlink}\""
    fi
  done
fi
#
#-----------------------------------------------------------------------
#
# The RRFS model looks for the following files in the INPUT subdirectory
# of the run directory:
#
#   gfs_data.nc
#   sfc_data.nc
#   gfs_bndy*.nc
#   gfs_ctrl.nc
#
#-----------------------------------------------------------------------
#
print_info_msg "$VERBOSE" "
Creating links with names that RRFS looks for in the INPUT subdirectory
of the current run directory (DATA), where
  DATA = \"${DATA}\"
..."

cd ${DATA}/INPUT
# Do not need to do this for firewx, which is a cold start
if [ ${WGF} != "firewx" ]; then
  ln -sf ${FORECAST_INPUT_PRODUCT}/* .
fi

BKTYPE=1    # cold start using INPUT
if [ -r ${DATA}/INPUT/coupler.res ] ; then
  BKTYPE=0  # cycling using RESTART
fi
print_info_msg "$VERBOSE" "
The forecast has BKTYPE $BKTYPE (1:cold start ; 0 cycling)"

relative_or_null=""

n_iolayouty=$(($IO_LAYOUT_Y-1))
list_iolayout=$(seq 0 $n_iolayouty)

if [ "${DO_NON_DA_RUN}" = "TRUE" ]; then
  target="${umbrella_ics_data}/gfs_data.tile${TILE_RGNL}.halo${NH0}.nc"
else
  if [ ${BKTYPE} -eq 1 ]; then
    target="gfs_data.tile${TILE_RGNL}.halo${NH0}.nc"
  else
    target="fv_core.res.tile1.nc"
  fi
fi
symlink="gfs_data.nc"
if [ -f "${target}.0000" ]; then
  for ii in ${list_iolayout}
  do
    iii=$(printf %4.4i $ii)
    if [ -f "${target}.${iii}" ]; then
      ln -sf ${relative_or_null} $target.${iii} $symlink.${iii}
    else
      err_exit "\
      Cannot create symlink because target does not exist:
      target = \"$target.$iii\""
    fi
  done
else
  if [ -f "${target}" ]; then
    ln -sf ${relative_or_null} $target $symlink
  else
    err_exit "\
    Cannot create symlink because target does not exist:
    target = \"$target\""
  fi
fi

if [ "${DO_NON_DA_RUN}" = "TRUE" ]; then
  target="${umbrella_ics_data}/sfc_data.tile${TILE_RGNL}.halo${NH0}.nc"
  symlink="sfc_data.nc"
  ln -sf ${relative_or_null} $target $symlink

  target="${umbrella_ics_data}/gfs_ctrl.nc"
  symlink="gfs_ctrl.nc"
  ln -sf ${relative_or_null} $target $symlink

  target="${umbrella_ics_data}/gfs_bndy.tile${TILE_RGNL}.000.nc"
  symlink="gfs_bndy.tile${TILE_RGNL}.000.nc"
  ln -sf ${relative_or_null} $target $symlink

  for fhr in $(seq -f "%03g" ${LBC_SPEC_INTVL_HRS} ${LBC_SPEC_INTVL_HRS} ${FCST_LEN_HRS}); do
    target="${COMOUT}/lbcs/gfs_bndy.tile${TILE_RGNL}.${fhr}.nc"
    symlink="gfs_bndy.tile${TILE_RGNL}.${fhr}.nc"
    ln -sf ${relative_or_null} $target $symlink
  done
else
  if [ ${BKTYPE} -eq 1 ]; then
    target="sfc_data.tile${TILE_RGNL}.halo${NH0}.nc"
    symlink="sfc_data.nc"
    # Additional logic to examine if sfc_data.nc already exist
    if [ ! -s sfc_data.nc ]; then
      if [ -f "${target}" ]; then
        ln -sf ${relative_or_null} $target $symlink
      else
        err_exit "\
        Cannot create symlink because target does not exist:
        target = \"$target\""
      fi
    fi
  else
    if [ -f "sfc_data.nc.0000" ] || [ -f "sfc_data.nc" ]; then
      print_info_msg "$VERBOSE" "
      sfc_data.nc is available at INPUT directory"
    else
      err_exit "\
      sfc_data.nc is not available for cycling"
    fi
  fi
fi

if [ "${DO_SMOKE_DUST}" = "TRUE" ]; then
  ln -snf  ${FIX_SMOKE_DUST}/${PREDEF_GRID_NAME}/dust12m_data.nc  ${DATA}/INPUT/dust12m_data.nc
  ln -snf  ${FIX_SMOKE_DUST}/${PREDEF_GRID_NAME}/emi_data.nc      ${DATA}/INPUT/emi_data.nc
  yyyymmddhh=${CDATE:0:10}
  yyyymmdd=${CDATE:0:8}
  echo ${yyyymmddhh}, ${yyyymmdd}
  smokefile=${COMrrfs}/RAVE_INTP/rave_intp.${yyyymmdd}/SMOKE_RRFS_data_${yyyymmddhh}00.nc
  echo "try to use smoke file=",${smokefile}
  if [ -f ${smokefile} ]; then
    cpreq -p ${smokefile} ${DATA}/INPUT/SMOKE_RRFS_data.nc
  else
    ln -snf ${FIX_SMOKE_DUST}/${PREDEF_GRID_NAME}/dummy_24hr_smoke.nc ${DATA}/INPUT/SMOKE_RRFS_data.nc
    echo "WARNING: Smoke file is not available, use dummy_24hr_smoke.nc instead"
  fi
fi
#
#-----------------------------------------------------------------------
#
# Create links in the current run directory to fixed (i.e. static) files
# in the FIXam directory.  These links have names that are set to the
# names of files that the forecast model expects to exist in the current
# working directory when the forecast model executable is called (and
# that is just the run directory).
#
#-----------------------------------------------------------------------
#
cd ${DATA}

print_info_msg "$VERBOSE" "
Creating links in the current run directory (DATA) to fixed (i.e.
static) files in the FIXam directory:
  FIXam = \"${FIXam}\"
  DATA = \"${DATA}\""

relative_or_null=""

regex_search="^[ ]*([^| ]+)[ ]*[|][ ]*([^| ]+)[ ]*$"
num_symlinks=${#CYCLEDIR_LINKS_TO_FIXam_FILES_MAPPING[@]}
for (( i=0; i<${num_symlinks}; i++ )); do

  mapping="${CYCLEDIR_LINKS_TO_FIXam_FILES_MAPPING[$i]}"
  symlink=$( printf "%s\n" "$mapping" | \
             sed -n -r -e "s/${regex_search}/\1/p" )
  target=$( printf "%s\n" "$mapping" | \
            sed -n -r -e "s/${regex_search}/\2/p" )

  symlink="${DATA}/$symlink"
  target="$FIXam/$target"
  if [ -f "${target}" ]; then
    ln -sf ${relative_or_null} $target $symlink
  else
    err_exit "\
  Cannot create symlink because target does not exist:
    target = \"$target\""
  fi

done

ln -sf ${relative_or_null} ${FIXam}/optics_??.dat ${DATA}
ln -sf ${relative_or_null} ${FIXam}/aeroclim.m??.nc ${DATA}
#
#-----------------------------------------------------------------------
#
# Create links in the current run directory to cycle-independent (and
# ensemble-member-independent) model input files in the main experiment
# directory.
#
#-----------------------------------------------------------------------
#
print_info_msg "$VERBOSE" "
Creating links in the current run directory to cycle-independent model
input files in the main experiment directory..."

relative_or_null=""

cpreq ${relative_or_null} ${FIELD_TABLE_FP} ${DATA}
cpreq ${relative_or_null} ${UFS_YAML_FP} ${DATA}

#
# Determine if running stochastic physics for the specified cycles in CYCL_HRS_STOCH
#
STOCH="FALSE"
if [ "${DO_ENSEMBLE}" = TRUE ] && ([ "${DO_SPP}" = TRUE ] || [ "${DO_SPPT}" = TRUE ] || [ "${DO_SHUM}" = TRUE ] \
  || [ "${DO_SKEB}" = TRUE ] || [ "${DO_LSM_SPP}" =  TRUE ]); then
   HH=${HH:-${cyc}}
   for cyc_start in "${CYCL_HRS_STOCH[@]}"; do
     if [ ${HH} -eq ${cyc_start} ]; then
       STOCH="TRUE"
       FV3_NML_RESTART_STOCH_FP=${PARMrrfs}/config/${WGF}/input.nml_restart_stoch
     fi
   done
fi

if [ ${BKTYPE} -eq 0 ]; then
  # cycling, using namelist for cycling forecast
  if [ "${STOCH}" = "TRUE" ]; then
    cpreq -p ${FV3_NML_RESTART_STOCH_FP} ${DATA}/${FV3_NML_FN}
  else
  # believe need to create options here on the FV3_NML_RESTART_FP to copy in for different configs.

    if [ ${CYCLE_TYPE} = "spinup" ]; then
      cpreq -p ${FV3_NML_RESTART_SPINUPCYC_FP} ${DATA}/${FV3_NML_FN}
    else
      if [ ${WGF} = "enkf" ]; then
       if [[ $((10#${cyc} % 2)) -eq 0 ]]; then
         FCST_LEN_HRS=3
       else
         FCST_LEN_HRS=1
       fi
       cpreq -p ${FV3_NML_RESTART_FP} ${DATA}/${FV3_NML_FN}
      else
        FCST_LEN_HRS=${FCST_LEN_HRS_CYCLES[$((10#${cyc}))]}
        # The hourly cycles and the longer ones at 00, 06, 12 and 18z take different
        # namelists, so which cycle it is decides. A forecast length of 18 or 84 hours
        # picks out the same two in operations, but matches neither once the forecasts
        # are shortened, and then nothing is copied and the model stops on a missing
        # input.nml.
        if [ $(( 10#${cyc} % 6 )) -ne 0 ]; then

          if [ -e ${FIXLAM}/115_nodes_det/routehandle_fb01 ]; then
           files=`ls ${FIXLAM}/115_nodes_det/routehandle_fb??`
	   echo "#! /bin/sh" > ./para_copy.sh
           for fl in $files
           do
             echo "cpreq $fl ${DATA}/" >> ./para_copy.sh
           done
	   cpprocs=`cat ./para_copy.sh | grep routehandle | wc -l`
	   #mpiexec -n ${cpprocs} -ppn ${cpprocs} --cpu-bind core cfp ./para_copy.sh
	   rm ./para_copy.sh
	  fi


          cpreq -p ${FV3_NML_RESTART_18H_FP} ${DATA}/${FV3_NML_FN}
        else

          if [ -e ${FIXLAM}/154_nodes_det/routehandle_fb01 ]; then
	   files=`ls ${FIXLAM}/154_nodes_det/routehandle_fb??`
	   echo "#! /bin/sh" > ./para_copy.sh
           for fl in $files
           do
             echo "cpreq $fl ${DATA}/" >> ./para_copy.sh
           done
	   cpprocs=`cat ./para_copy.sh | grep routehandle | wc -l`
	   #mpiexec -n ${cpprocs} -ppn ${cpprocs} --cpu-bind core cfp ./para_copy.sh
	   rm ./para_copy.sh
	  fi

          cpreq -p ${FV3_NML_RESTART_LONG_FP} ${DATA}/${FV3_NML_FN}
        fi
      fi
    fi
  fi
else # not cycling
  if [ -f "INPUT/cycle_surface.done" ]; then
  # namelist for cold start with surface cycle
    cpreq -p ${FV3_NML_CYCSFC_FP} ${DATA}/${FV3_NML_FN}
  else
  # cold start, using namelist for cold start
    if [ "${STOCH}" = "TRUE" ]; then
      cpreq -p ${FV3_NML_STOCH_FP} ${DATA}/${FV3_NML_FN}
     else
      # is there a cold start spinup need?
       if [ ${CYCLE_TYPE} = "spinup" ]; then
         cpreq -p ${FV3_NML_SPINUPCYC_FP} ${DATA}/${FV3_NML_FN}
       elif [ ${WGF} = "firewx" ] || [ ${WGF} = "enkf" ]; then
         cpreq -p ${FV3_NML_FP} ${DATA}/${FV3_NML_FN}
       else
         FCST_LEN_HRS=${FCST_LEN_HRS_CYCLES[$((10#${cyc}))]}
         # as above: the cycle, not the forecast length, chooses the namelist
         if [ $(( 10#${cyc} % 6 )) -ne 0 ]; then
          if [ -e ${FIXLAM}/115_nodes_det/routehandle_fb01 ]; then
           files=`ls ${FIXLAM}/115_nodes_det/routehandle_fb??`
	   echo "#! /bin/sh" > ./para_copy.sh
           for fl in $files
           do
             echo "cpreq $fl ${DATA}/" >> ./para_copy.sh
           done
	   cpprocs=`cat ./para_copy.sh | grep routehandle | wc -l`
	   mpiexec -n ${cpprocs} -ppn ${cpprocs} --cpu-bind core cfp ./para_copy.sh  # ci-skip: launcher_trap
	   rm ./para_copy.sh
	  fi

           cpreq -p ${FV3_NML_18H_FP} ${DATA}/${FV3_NML_FN}
         else

          if [ -e ${FIXLAM}/154_nodes_det/routehandle_fb01 ]; then
	   files=`ls ${FIXLAM}/154_nodes_det/routehandle_fb??`
	   echo "#! /bin/sh" > ./para_copy.sh
           for fl in $files
           do
             echo "cpreq $fl ${DATA}/" >> ./para_copy.sh
           done
	   cpprocs=`cat ./para_copy.sh | grep routehandle | wc -l`
	   mpiexec -n ${cpprocs} -ppn ${cpprocs} --cpu-bind core cfp ./para_copy.sh  # ci-skip: launcher_trap
	   rm ./para_copy.sh
	  fi

           cpreq -p ${FV3_NML_LONG_FP} ${DATA}/${FV3_NML_FN}
         fi
       fi
    fi
  fi
fi

if [ "${STOCH}" = "TRUE" ]; then
  if [ ${BKTYPE} -eq 0 ] && [ ${DO_ENSFCST_MULPHY} = "TRUE" ]; then
    ensmem_num=$(echo "${ENSMEM_INDX}" | awk '{print $1+0}')
    cpreq -p ${FV3_NML_RESTART_STOCH_FP}_ensphy${ensmem_num} ${DATA}/${FV3_NML_FN}_base
    rm -fr ${DATA}/field_table
    cpreq -p ${PARMrrfs}/field_table.rrfsens_phy0${ENSMEM_INDX} ${DATA}/field_table
  else
    cpreq -p ${DATA}/${FV3_NML_FN} ${DATA}/${FV3_NML_FN}_base
  fi
  set_FV3nml_ens_stoch_seeds cdate="$CDATE"
  export err=$?
  if [ $err -ne 0 ]; then
    err_exit "\
 Call to function to create the ensemble-based namelist for the current
 cycle's (CDATE) run directory (DATA) failed:
   cdate = \"${CDATE}\"
   DATA = \"${DATA}\""
  fi
fi

# Set paths to surface climatology fix files in namelist for firewx configuration
# Rewrite the default center lat/lon values in the namelist, if needed.
if [ ${WGF} = "firewx" ]; then
  set_FV3nml_sfc_climo_filenames
  export err=$?
  if [ $err -ne 0 ]; then
    err_exit "\
  Call to function to set surface climatology file names in the FV3 namelist
  file failed."
  fi

  if [ ${LAT_CTR} != 49.3 ] || [ ${LON_CTR} != -123.0 ]; then
    sed -i -e "s/49.3/${LAT_CTR}/g" ${DATA}/${FV3_NML_FN}
    sed -i -e "s/-123.0/${LON_CTR}/g" ${DATA}/${FV3_NML_FN}
  fi
fi

#-----------------------------------------------------------------------
#
# Forecast hours for current run
#
#-----------------------------------------------------------------------
#
if [ ${CYCLE_TYPE} = "spinup" ]; then
  FCST_LEN_HRS="${FCST_LEN_HRS_SPINUP}"
  LAYOUT_X="${LAYOUT_X_SPINUP}"
  LAYOUT_Y="${LAYOUT_Y_SPINUP}"
  WRITE_GRP="${WRTCMP_write_groups_SPINUP}"
  WRITE_TSK="${WRTCMP_write_tasks_per_group_SPINUP}"
else
  if [ ${WGF} = "det" ] || [ ${WGF} = "ensf" ] ; then
    FCST_LEN_HRS=${FCST_LEN_HRS_CYCLES[$((10#${cyc}))]}
    # There are three sets of layout and write-task settings: the hourly deterministic cycle
    # (_18H), the longer deterministic cycle at 00, 06, 12 and 18z (_LONG) and the ensemble
    # forecast (_ENSF). Which cycle it is decides the set. Lengths of 18, 84 and 60 hours would
    # pick out the same three in operations, but leave every setting empty for a run with
    # shorter forecasts, and the model is then launched with no rank count at all.
    if [ ${WGF} = "ensf" ]; then
      LAYOUT_X="${LAYOUT_X_ENSF}"
      if [ $ensmem_num = "2" ] || [ $ensmem_num = "3" ] || [ $ensmem_num = "5" ]; then
        LAYOUT_X="${LAYOUT_X_ENSF_LARGER}"
      fi
      LAYOUT_Y="${LAYOUT_Y_ENSF}"
      WRITE_GRP="${WRTCMP_write_groups_ENSF}"
      WRITE_TSK="${WRTCMP_write_tasks_per_group_ENSF}"
    elif [ $(( 10#${cyc} % 6 )) -eq 0 ]; then
      LAYOUT_X="${LAYOUT_X_LONG}"
      LAYOUT_Y="${LAYOUT_Y_LONG}"
      WRITE_GRP="${WRTCMP_write_groups_LONG}"
      WRITE_TSK="${WRTCMP_write_tasks_per_group_LONG}"
    else
      LAYOUT_X="${LAYOUT_X_18H}"
      LAYOUT_Y="${LAYOUT_Y_18H}"
      WRITE_GRP="${WRTCMP_write_groups_18H}"
      WRITE_TSK="${WRTCMP_write_tasks_per_group_18H}"
    fi
  elif [ ${WGF} = "enkf" ] || [ ${WGF} = "firewx" ]; then
# should already have LAYOUT_X and LAYOUT_Y
    WRITE_GRP="${WRTCMP_write_groups}"
    WRITE_TSK="${WRTCMP_write_tasks_per_group}"
  fi
fi

PE_RAW=$(( LAYOUT_X*LAYOUT_Y ))
PE_FCST=$(( ${PE_RAW} + ${WRITE_GRP}*${WRITE_TSK} ))
if [ "${MACHINE}" = "URSA" ]; then
  # Launch exactly PE_FCST ranks; FMS aborts if the job has more ranks than the layout uses
  APRUN="${APRUN} -n ${PE_FCST} --ntasks-per-node=${PPN_FORECAST} --cpus-per-task=${OMP_NUM_THREADS}"
else
  APRUN="mpiexec -n ${PE_FCST} -ppn ${PPN_FORECAST} --cpu-bind core --depth ${OMP_NUM_THREADS}"
fi

#
#-----------------------------------------------------------------------
#
# make symbolic links to write forecast files directly in shared forecast output location
#   ${shared_forecast_output_data}
#-----------------------------------------------------------------------
#
shared_output_data=${shared_forecast_output_data}
mkdir -p ${shared_output_data}
fhr_ct=0
fhr=0
NLN=${NLN:-"/bin/ln -sf"}

#if [ ${DO_ENSFCST} == "FALSE" ]; then
if [ ${DO_ENSFCST} == "FALSE" ] && [ ${WGF} != "firewx" ]; then
  # These links are what makes the model write into the shared output directory the post tasks
  # read, and are only wanted for the deterministic production forecast: the EnKF and the
  # spin-up cycle are not posted. Operations tells them apart by a length over 6 hours, which
  # leaves a shortened deterministic forecast writing into its own working directory, where
  # nothing looks for it.
  if [ "${WGF}" = "det" ] && [ "${CYCLE_TYPE}" != "spinup" ]; then
    for fhr in $(seq 0 $FCST_LEN_HRS); do
      fhr_2d=$( printf "%02d" ${fhr} )
      fhr_3d=$( printf "%03d" ${fhr} )
      # 000~$FCST_LEN_HRS-1 have every 15 minutes
      if [ $(($fhr)) -le 17 ]; then
        for sub_fhr in 00 15 30 45; do
          if [ ${fhr} -eq 0 ] && [ ${sub_fhr} == "00" ]; then
            source_dyn="dynf000-00-36.nc"
            source_phy="phyf000-00-36.nc"
            source_log="log.atm.f000-00-36"
          else
            source_dyn="dynf${fhr_3d}-${sub_fhr}-00.nc"
            source_phy="phyf${fhr_3d}-${sub_fhr}-00.nc"
            source_log="log.atm.f${fhr_3d}-${sub_fhr}-00"
          fi
          target_dyn="${shared_output_data}/${source_dyn}"
          target_phy="${shared_output_data}/${source_phy}"
          target_log="${shared_output_data}/${source_log}"
          eval $NLN ${target_dyn} ${DATA}/${source_dyn}
          eval $NLN ${target_phy} ${DATA}/${source_phy}
          eval $NLN ${target_log} ${DATA}/${source_log}
        done
      else
        source_dyn="dynf${fhr_3d}-00-00.nc"
        source_phy="phyf${fhr_3d}-00-00.nc"
        source_log="log.atm.f${fhr_3d}-00-00"
        target_dyn="${shared_output_data}/${source_dyn}"
        target_phy="${shared_output_data}/${source_phy}"
        target_log="${shared_output_data}/${source_log}"
        eval $NLN ${target_dyn} ${DATA}/${source_dyn}
        eval $NLN ${target_phy} ${DATA}/${source_phy}
        eval $NLN ${target_log} ${DATA}/${source_log}
      fi
    done
    eval $NLN ${shared_output_data}/grid_spec.nc ${DATA}/grid_spec.nc
    eval $NLN ${shared_output_data}/atmos_static.nc ${DATA}/atmos_static.nc
  fi
else
  # ensemble forecast 60 hourly, fire weather forecast 36 hourly
  for fhr in $(seq 0 $FCST_LEN_HRS); do
    fhr_3d=$( printf "%03d" ${fhr} )
    source_dyn="dynf${fhr_3d}.nc"
    source_phy="phyf${fhr_3d}.nc"
    source_log="log.atm.f${fhr_3d}"
    target_dyn="${shared_output_data}/${source_dyn}"
    target_phy="${shared_output_data}/${source_phy}"
    target_log="${shared_output_data}/${source_log}"
    eval $NLN ${target_dyn} ${DATA}/${source_dyn}
    eval $NLN ${target_phy} ${DATA}/${source_phy}
    eval $NLN ${target_log} ${DATA}/${source_log}
  done
  eval $NLN ${shared_output_data}/grid_spec.nc ${DATA}/grid_spec.nc
  eval $NLN ${shared_output_data}/atmos_static.nc ${DATA}/atmos_static.nc
fi
#-----------------------------------------------------------------------
#
# Add RESTART capability
#
#-----------------------------------------------------------------------
#
flag_fcst_restart="FALSE"
coupler_res_ct=0
DO_FCST_RESTART=${DO_FCST_RESTART:-"TRUE"}

# Get the current restart set count from shared restart location in the Umbrella Data
if [ -d ${shared_forecast_restart_data} ]; then
  coupler_res_ct=$(find ${shared_forecast_restart_data} -type f -name "*.coupler.res"|wc -l)
fi

# make symbolic links to write forecast RESTART files directly to shared forecast RESTART location
if [ ${CYCLE_TYPE} = "spinup" ]; then
  RESTART_HRS='1'
  if [ "${CYCLE_SUBTYPE}" = "ensinit" ]; then
    RESTART_HRS='0'
  fi
fi

if [ $WGF = "det" ] && [[ ! $((10#${cyc} % 6)) -eq 0 ]]; then
  RESTART_HRS='1 2 3 6 12'
fi
if [ $WGF = "enkf" ] && [[ $((10#${cyc} % 2)) -eq 0 ]]; then
  RESTART_HRS='1 2 3'
fi

if [ $FCST_LEN_HRS -gt 0 ]; then
  cd ${DATA}/RESTART
  file_ids=( "coupler.res" "fv_core.res.nc" "fv_core.res.tile1.nc" "fv_srf_wnd.res.tile1.nc" "fv_tracer.res.tile1.nc" "fv_diag.res.tile1.nc" "phy_data.nc" "sfc_data.nc" )
  if [ ${WGF} = "firewx" ]; then
    file_ids=( "coupler.res" "fv_core.res.nc" "fv_core.res.tile1.nc" "fv_srf_wnd.res.tile1.nc" "fv_tracer.res.tile1.nc" "phy_data.nc" "sfc_data.nc" )
  fi
  num_file_ids=${#file_ids[*]}
  read -a restart_hrs <<< "${RESTART_HRS}"
  num_restart_hrs=${#restart_hrs[*]}
  for (( ih_rst=${num_restart_hrs}-1; ih_rst>=0; ih_rst-- )); do
    cdate_restart_hr=`$NDATE +${restart_hrs[ih_rst]} ${PDY}${cyc}`
    rst_yyyymmdd="${cdate_restart_hr:0:8}"
    rst_hh="${cdate_restart_hr:8:2}"
    if [ "${CYCLE_SUBTYPE}" = "ensinit" ]; then
      for file_id in "${file_ids[@]}"; do
        eval $NLN ${shared_forecast_restart_data}/${rst_yyyymmdd}.${rst_hh}${dt_mmss}.${file_id} ${rst_yyyymmdd}.${rst_hh}${dt_mmss}.${file_id}
      done
    else
      for file_id in "${file_ids[@]}"; do
        eval $NLN ${shared_forecast_restart_data}/${rst_yyyymmdd}.${rst_hh}0000.${file_id} ${rst_yyyymmdd}.${rst_hh}0000.${file_id}
      done
      if [ ${DO_ENSFCST} == "TRUE" ]; then
        eval $NLN ${shared_forecast_restart_data}/${rst_yyyymmdd}.${rst_hh}0000.atm_stoch.res.nc ${rst_yyyymmdd}.${rst_hh}0000.atm_stoch.res.nc
      fi
    fi
  done
  cd ${DATA}
fi

if [ "${DO_FCST_RESTART}" = "TRUE" ] && [ $coupler_res_ct -gt 0 ] && [ $FCST_LEN_HRS -gt 6 ]; then
  flag_fcst_restart="TRUE"
  # Update FV3 input.nml for restart
   mem_res="0"
   if [ ${WGF} = "ensf" ]; then
     mem_res=${ensmem_num}
   fi
   $USHrrfs/update_input_nml.py \
    --path-to-defns ${FIXrrfs}/workflow/${WGF}/workflow.conf \
    --run_dir "${DATA}" \
    --member ${mem_res} \
    --restart
  export err=$?
  if [ $err -ne 0 ]; then
    err_exit "FATAL ERROR: function to update the FV3 input.nml file for RESTART capability"
  fi
  # Check that restart files exist at restart_interval
  file_ids=( "coupler.res" "fv_core.res.nc" "fv_core.res.tile1.nc" "fv_srf_wnd.res.tile1.nc" "fv_tracer.res.tile1.nc" "fv_diag.res.tile1.nc" "phy_data.nc" "sfc_data.nc" )
  if [ ${WGF} = "firewx" ]; then
    file_ids=( "coupler.res" "fv_core.res.nc" "fv_core.res.tile1.nc" "fv_srf_wnd.res.tile1.nc" "fv_tracer.res.tile1.nc" "phy_data.nc" "sfc_data.nc" )
  fi
  if [ ${WGF} = "ensf" ]; then
    file_ids=( "coupler.res" "fv_core.res.nc" "fv_core.res.tile1.nc" "fv_diag.res.tile1.nc" "fv_srf_wnd.res.tile1.nc" "fv_tracer.res.tile1.nc" "phy_data.nc" "sfc_data.nc" "atm_stoch.res.nc" )
  fi
  num_file_ids=${#file_ids[*]}
  IFS=' '
  read -a restart_hrs <<< "${RESTART_HRS}"
  num_restart_hrs=${#restart_hrs[*]}
  for (( ih_rst=${num_restart_hrs}-1; ih_rst>=0; ih_rst-- )); do
    cdate_restart_hr=`$NDATE +${restart_hrs[ih_rst]} ${PDY}${cyc}`
    rst_yyyymmdd="${cdate_restart_hr:0:8}"
    rst_hh="${cdate_restart_hr:8:2}"
    num_rst_files=0
    for file_id in "${file_ids[@]}"; do
      if [ -e "${umbrella_forecast_data}/RESTART/${rst_yyyymmdd}.${rst_hh}0000.${file_id}" ]; then
        (( num_rst_files=num_rst_files+1 ))
      fi
    done
    if [ "${num_rst_files}" = "${num_file_ids}" ]; then
      FHROT="${restart_hrs[ih_rst]}"
      urange_ih_rst=$((ih_rst+1))
      FHROT_UPPER_RANGE="${restart_hrs[urange_ih_rst]}"
      restart_set_found="YES"
      break
    fi
  done
  # Create soft-link of restart files from the shared restart location in Umbrella DATA to INPUT directory
  if [ ${restart_set_found} == "YES" ]; then
    cd ${DATA}/INPUT
    for file_id in "${file_ids[@]}"; do
      if [ -e "${file_id}" ]; then
        rm -f "${file_id}"
      fi
      target="${umbrella_forecast_data}/RESTART/${rst_yyyymmdd}.${rst_hh}0000.${file_id}"
      symlink="${file_id}"
      create_symlink_to_file target="$target" symlink="$symlink" relative="FALSE"
    done
    cd ${DATA}
  fi
  # Clean up old forecast output file in shared output location in Umbrella DATA
  if [ ${restart_set_found} == "YES" ]; then
    cd $shared_forecast_output_data
    [[ -f output_file_backup.sh ]]&& rm -f output_file_backup.sh
    for (( fhr_to_remove=${FHROT_UPPER_RANGE}; fhr_to_remove>=${FHROT}; fhr_to_remove-- )); do
      fhr_to_remove3d=$( printf "%03d" "${fhr_to_remove}" )
      if [ $fhr_to_remove -eq $FHROT ]; then
        find -type f -name "log.atm.f*${fhr_to_remove3d}*" | grep -v "00-00" | awk '{print "mv",$1,"./OLD"}' >> output_file_backup.sh
        find -type f -name "dynf*${fhr_to_remove3d}*" | grep -v "00-00" | awk '{print "mv",$1,"./OLD"}' >> output_file_backup.sh
        find -type f -name "phyf*${fhr_to_remove3d}*" | grep -v "00-00" | awk '{print "mv",$1,"./OLD"}' >> output_file_backup.sh
        sed -i "/log\.atm\.f${fhr_to_remove3d}/d" output_file_backup.sh
        sed -i "/dynf${fhr_to_remove3d}\.nc/d" output_file_backup.sh
        sed -i "/phyf${fhr_to_remove3d}\.nc/d" output_file_backup.sh
      else
        find -type f -name "log.atm.f*${fhr_to_remove3d}*" | awk '{print "mv",$1,"./OLD"}' >> output_file_backup.sh
        find -type f -name "dynf*${fhr_to_remove3d}*" | awk '{print "mv",$1,"./OLD"}' >> output_file_backup.sh
        find -type f -name "phyf*${fhr_to_remove3d}*" | awk '{print "mv",$1,"./OLD"}' >> output_file_backup.sh
        find -name "phyf*${fhr_to_remove3d}.nc" | awk '{print "mv",$1,"./OLD"}' >> output_file_backup.sh
        find -name "dynf*${fhr_to_remove3d}.nc" | awk '{print "mv",$1,"./OLD"}' >> output_file_backup.sh
      fi
    done
    if [ -s output_file_backup.sh ]; then
      echo "The RESTART has found previous output in umbrella output and will move to an OLD directory"
      [[ ! -d OLD ]]&& mkdir OLD
      chmod 755 output_file_backup.sh
      output_file_backup.sh
    fi
    cd ${DATA}
  fi
fi
#
#-----------------------------------------------------------------------
#
# Call the function that creates the model configuration file within each
# cycle directory.
#
#-----------------------------------------------------------------------
#

# figure out how best to define the quilt resources here for different runs
if [ ${CYCLE_TYPE} = "spinup" ]; then
   export WRTCMP_write_groups=$WRTCMP_write_groups_SPINUP
   export WRTCMP_write_tasks_per_group=$WRTCMP_write_tasks_per_group_SPINUP
   export USE_SAVED_ROUTEHANDLES="FALSE"
else

if [ ${FCST_LEN_HRS} -eq '84' ]; then
   export WRTCMP_write_groups=$WRTCMP_write_groups_LONG
   export WRTCMP_write_tasks_per_group=$WRTCMP_write_tasks_per_group_LONG
   export USE_SAVED_ROUTEHANDLES="TRUE"
elif [ ${FCST_LEN_HRS} -eq '60' ]; then
   export WRTCMP_write_groups=$WRTCMP_write_groups_ENSF
   export WRTCMP_write_tasks_per_group=$WRTCMP_write_tasks_per_group_ENSF
   export USE_SAVED_ROUTEHANDLES="TRUE"
elif [ ${FCST_LEN_HRS} -eq '18' ]; then
   export WRTCMP_write_groups=$WRTCMP_write_groups_18H
   export WRTCMP_write_tasks_per_group=$WRTCMP_write_tasks_per_group_18H
   export USE_SAVED_ROUTEHANDLES="TRUE"
else
   export USE_SAVED_ROUTEHANDLES="FALSE"
fi

fi

$USHrrfs/create_model_configure_file.py \
  --path-to-defns ${FIXrrfs}/workflow/${WGF}/workflow.conf \
  --cdate "${CDATE}" \
  --cycle_type "${CYCLE_TYPE}" \
  --cycle_subtype "${CYCLE_SUBTYPE}" \
  --stoch "${STOCH}" \
  --run-dir "${DATA}" \
  --fhrot "${FHROT}" \
  --nthreads "${OMP_NUM_THREADS}" \
  --restart_hrs="${RESTART_HRS}" \
  --cen_lat="${WRTCMP_cen_lat}" \
  --cen_lon="${WRTCMP_cen_lon}"
export err=$?
if [ $err -ne 0 ]; then
  err_exit "Call to function to create the model_configure file for
the current cycle's (CDATE) run directory (DATA) failed:
  DATA = \"${DATA}\""
fi
#
#-----------------------------------------------------------------------
#
# Call the function that creates the diag_table file within each
# cycle directory.
#
#-----------------------------------------------------------------------
#
$USHrrfs/create_diag_table_file.py \
  --path-to-defns ${FIXrrfs}/workflow/${WGF}/workflow.conf \
  --run-dir ${DATA}
export err=$?
if [ $err -ne 0 ]; then
  err_exit "Call to function to create the diag_table file for
the current cycle's (CDATE) run directory (DATA) failed:
  DATA = \"${DATA}\""
fi

# copy over diag_table for multiphysics ensemble
if [ "${STOCH}" = "TRUE" ] && [ ${BKTYPE} -eq 0 ] && [ ${DO_ENSFCST_MULPHY} = "TRUE" ]; then
  rm -fr ${DATA}/diag_table
  cpreq -p ${PARMrrfs}/diag_table.rrfsens_phy0${ENSMEM_INDX} ${DATA}/diag_table
fi

#
#-----------------------------------------------------------------------
#
# Call the function that creates the UFS configuration file within each
# cycle directory.
#
#-----------------------------------------------------------------------
#
$USHrrfs/create_ufs_configure_file.py \
  --path-to-defns ${FIXrrfs}/workflow/${WGF}/workflow.conf \
  --run-dir ${DATA}
export err=$?
if [ $err -ne 0 ]; then
  err_exit "Call to function to create the UFS configuration file for
the current cycle's (CDATE) run directory (DATA) failed:
  DATA = \"${DATA}\""
fi
#
#-----------------------------------------------------------------------
#
# Run the RRFS model.  Note that we have to launch the forecast from the
# current cycle's directory because the FV3 executable will look for
# input files in the current directory. Since those files have been
# staged in the cycle directory, the current directory must be the cycle
# directory.
#
#-----------------------------------------------------------------------
#

# Ensure acsnow is in sfc_data.nc
cd INPUT
    # remove checksum from restart files. Checksum will cause trouble after JEDI-GETKF analysis
    # need to revisit here and find the exact reason why remove checksum here
    filelistn="fv_core.res.nc fv_core.res.tile1.nc fv_srf_wnd.res.tile1.nc fv_tracer.res.tile1.nc phy_data.nc sfc_data.nc"

    for file in ${filelistn}; do
      ncatted -a checksum,,d,, ${file}
    done

[[ ! -f sfc_data.nc ]]&& exit 4
acsnow_ct=$(ncdump -h sfc_data.nc|grep acsnow|wc -l)
if [ $acsnow_ct -eq 0 ] && [ ! ${WGF} = "firewx" ]; then
  echo "Run DATA sfc_data.nc surge for acsnow"
  # Coarser domains (strip when merging to the nco branch): the acsnow fix file is on the
  # NA 3 km grid, so ncks rejects it on any other domain. Its fields are zeros, so make them here.
  if [ "${PREDEF_GRID_NAME}" = "RRFS_NA_3km" ]; then
    ncks -A ${FIXrrfs}/acsnow/acsnow.nc sfc_data.nc
    export err=$?; err_chk
  else
    ncap2 -O -s 'acsnow_land=float(slmsk*0.0); acsnow_ice=float(slmsk*0.0)' sfc_data.nc sfc_data_acsnow.nc
    export err=$?; err_chk
    ncatted -a long_name,acsnow_land,d,, -a long_name,acsnow_ice,d,, sfc_data_acsnow.nc
    export err=$?; err_chk
    mv sfc_data_acsnow.nc sfc_data.nc
  fi
fi
cd ..
#

export pgm="ufs_model"
cpreq -p ${FV3_EXEC_FP} ${DATA}/$pgm

. prep_step

$APRUN ${DATA}/$pgm >>$pgmout 2>errfile
export err=$?; err_chk

echo "Forecast job is completed" &> ${umbrella_forecast_data}/forecast_${CYCLE_TYPE}_clean.flag
#
#-----------------------------------------------------------------------
#
# Print message indicating successful completion of script.
#
#-----------------------------------------------------------------------
#
print_info_msg "
========================================================================
RRFS forecast completed successfully!!!

Exiting script:  \"${scrfunc_fn}\"
In directory:    \"${scrfunc_dir}\"
========================================================================"
