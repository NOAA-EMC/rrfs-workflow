#!/bin/bash
set -x

source "${FIXrrfs}"/workflow/"${WGF}"/workflow.conf

export FIXam=${FIXam:-${HOMErrfs}/fix/am}
export FIXLAM=${FIXLAM:-${HOMErrfs}/fix/lam/RRFS_NA_3km}
export FIX_GSI="${FIXrrfs}/gsi"
export OBSPATH_NSSLMOSIAC="${DCOMROOT}/ldmdata/obs/upperair/mrms/conus/MergedReflectivityQC"
export RDASAPP_DIR="${RDASAPP_DIR:-${HOMErrfs}/sorc/RDASApp}"
export DO_IODA_MRMS=${DO_IODA_MRMS:-"TRUE"}
export DO_IODA_MRMS="TRUE"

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

This is the ex-script for the task that runs the radar reflectivity
preprocessing with RRFS for the specified cycle.
========================================================================"
#
#-----------------------------------------------------------------------
#
# Configuration Parameters
#
#-----------------------------------------------------------------------
#
if [ "${RUN}" == "enkfrrfs" ]; then
  export RADAR_REF_THINNING="2"
else
  export RADAR_REF_THINNING="1"
fi
#
#-----------------------------------------------------------------------
#
print_input_args valid_args
#
#-----------------------------------------------------------------------
#
# Set environment
#
#-----------------------------------------------------------------------
#
ulimit -a

case ${MACHINE} in
#
"WCOSS2")
  ncores=$(( NNODES_PROCESS_RADAR*PPN_PROCESS_RADAR))
  APRUN="mpiexec -n ${ncores} -ppn ${PPN_PROCESS_RADAR}"
  ;;
#
"URSA")
  ncores=$(( NNODES_PROCESS_RADAR*PPN_PROCESS_RADAR))
  APRUN="srun --export=ALL -n ${ncores} --ntasks-per-node=${PPN_PROCESS_RADAR}"
  ;;
#
"HERA")
  APRUN="srun --export=ALL"
  ;;
#
"JET")
  APRUN="srun --export=ALL"
  ;;
#
"ORION")
  APRUN="srun --export=ALL"
  ;;
#
"HERCULES")
  APRUN="srun --export=ALL"
  ;;
#
esac

#
#-----------------------------------------------------------------------
#
# Extract from CDATE the starting year, month, day, and hour of the
# forecast.  These are needed below for various operations.
#
#-----------------------------------------------------------------------
#
START_DATE=$(echo "${CDATE}" | sed 's/\([[:digit:]]\{2\}\)$/ \1/')
YYYYMMDDHH=${CDATE}
JJJ=$(date +%j -d "${START_DATE}")

YYYY=${YYYYMMDDHH:0:4}
MM=${YYYYMMDDHH:4:2}
DD=${YYYYMMDDHH:6:2}
HH=${YYYYMMDDHH:8:2}
YYYYMMDD=${YYYYMMDDHH:0:8}
#
#-----------------------------------------------------------------------
#
# Find cycle type: cold or warm
#  BKTYPE=0: warm start
#  BKTYPE=1: cold start
#
#-----------------------------------------------------------------------
#
BKTYPE=0
if [ "${DO_SPINUP}" = "TRUE" ]; then
  if [ "${CYCLE_TYPE}" = "spinup" ]; then
    for cyc_start in "${CYCL_HRS_SPINSTART[@]}"; do
      if [ "${HH}" -eq "${cyc_start}" ]; then
        BKTYPE=1
      fi
    done
  fi
else
  for cyc_start in "${CYCL_HRS_PRODSTART[@]}"; do
    if [ "${HH}" -eq "${cyc_start}" ]; then
        BKTYPE=1
    fi
  done
fi

n_iolayouty=$((IO_LAYOUT_Y - 1))
list_iolayout=$(seq 0 ${n_iolayouty})
#
#-----------------------------------------------------------------------
#
# Loop through different time levels
# Get into working directory
#
#-----------------------------------------------------------------------
#
print_info_msg "${VERBOSE}" "
Getting into working directory for radar reflectivity process ..."

export pgm="rrfs_util_process_NSSL_mosaic.exe"
. prep_step

for bigmin in "${RADARREFL_TIMELEVEL[@]}"; do
  bigmin=$( printf %2.2i "${bigmin}" )
  mkdir "${DATA}"/"${bigmin}"
  cd "${DATA}"/"${bigmin}"

  fixdir=${FIX_GSI}/
  fixgriddir=${FIX_GSI}/${PREDEF_GRID_NAME}

  print_info_msg "${VERBOSE}" "fixdir is ${fixdir}"
  print_info_msg "${VERBOSE}" "fixgriddir is ${fixgriddir}"
  #
  #-----------------------------------------------------------------------
  #
  # link or copy background files
  #
  #-----------------------------------------------------------------------
  #
  cpreq -p "${fixgriddir}"/fv3_grid_spec  fv3sar_grid_spec.nc
  #
  #-----------------------------------------------------------------------
  #
  # link/copy observation files to working directory
  #
  #-----------------------------------------------------------------------
  #
  case ${MACHINE} in
  "WCOSS2")
    # operational dcom MRMS is gzipped; staged retro MRMS is plain grib2
    if [ "${RETRO:-NO}" = "YES" ]; then
      obs_appendix=grib2
    else
      obs_appendix=grib2.gz
    fi
    ;;
  "JET" | "HERA" | "ORION" | "HERCULES" | "URSA")
    obs_appendix=grib2
  esac

  NSSL=${OBSPATH_NSSLMOSIAC}

  mrms="MergedReflectivityQC"
  #
  #-----------------------------------------------------------------------
  #
  # Link to the MRMS operational data
  #
  #-----------------------------------------------------------------------
  #
  echo "bigmin = ${bigmin}"
  echo "RADARREFL_MINS = ${RADARREFL_MINS[*]}"
  #
  #-----------------------------------------------------------------------
  #
  # Link to the MRMS operational data
  #
  #-----------------------------------------------------------------------
  #
  for min in "${RADARREFL_MINS[@]}"
  do
    min=$( printf %2.2i $((bigmin+min)) )
    echo "Looking for data valid:""${YYYY}""-""${MM}""-""${DD}"" ""${HH}"":""${min}"
    s=0
    while [[ ${s} -le 59 ]]; do
      ss=$(printf %2.2i ${s})
      nsslfiles=( "${NSSL}"/*"${mrms}"_00.50_"${YYYY}${MM}${DD}-${HH}${min}${ss}.${obs_appendix}" )
      if [ -s "${nsslfiles[0]}" ]; then
        echo 'Found '"${nsslfiles[0]}"
        nsslfiles=( "${NSSL}"/*"${mrms}"_*_"${YYYY}${MM}${DD}-${HH}${min}"*."${obs_appendix}" )
        numgrib2=${#nsslfiles[@]}
        echo 'Number of GRIB-2 files: '"${numgrib2}"
        if [ "${numgrib2}" -ge 10 ] && [ ! -e filelist_mrms ]; then
          cpreq -p "${nsslfiles[@]}" .
          printf '%s\n' "${nsslfiles[@]##*/}" > filelist_mrms
          echo 'Creating links for ${YYYY}${MM}${DD}-${HH}${min}'
        fi
      fi
      ((s+=1))
    done
  done
  #
  #-----------------------------------------------------------------------
  #
  # remove filelist_mrms if zero bytes
  #
  #-----------------------------------------------------------------------
  #
  if [ ! -s filelist_mrms ]; then
    rm -f filelist_mrms
  fi

  if [ -s filelist_mrms ]; then
     if [ "${obs_appendix}" == "grib2.gz" ]; then
        gzip -d -- ./*.gz
        mv filelist_mrms filelist_mrms_org
        ls MergedReflectivityQC_*_"${YYYY}""${MM}""${DD}"-"${HH}"????.grib2 > filelist_mrms
     fi

     numgrib2=$(wc -l < filelist_mrms)
     first_radar_file=$(head -n 1 filelist_mrms)
     radar_timestamp=${first_radar_file:9:6}
     print_info_msg "${VERBOSE}" "Using radar data from: ${radar_timestamp}"
     print_info_msg "${VERBOSE}" "NSSL grib2 file levels = ${numgrib2}"
  else
     echo "WARNING: Not enough radar reflectivity files in ${NSSL} available for loop ${bigmin}.  Will continue without it (radar data not critical)"
     # only email for det system twice per day
     if [[ "${WGF}" == "det" && "${CYCLE_TYPE}" == "prod" ]]; then
        if [[ "${cyc}" == "13" || "${cyc}" == "19" ]]; then
           cat << EOF > radar_warning.txt
WARNING: Not enough radar reflectivity files are available at the below path:
${NSSL}

RRFS cycle will continue without these files.

No immediate impact to integrity of delivered products.

Ops action: identify cause of missing radar data at the above path.
EOF
           mail.py -s "Missing Radar Data of Opportunity for RRFS" -v "${MAIL_TO}" < radar_warning.txt
        fi
     fi
     continue
  fi
  #
  #-----------------------------------------------------------------------
  #
  # copy bufr table from fix directory
  #
  #-----------------------------------------------------------------------
  BUFR_TABLE=${fixdir}/prepobs_prep_RAP.bufrtable

  cpreq -p "${BUFR_TABLE}" prepobs_prep.bufrtable
  #
  #-----------------------------------------------------------------------
  #
  # Build namelist and run executable
  #
  #   tversion      : data source version
  #                   = 1 NSSL 1 tile grib2 for single level
  #                   = 4 NSSL 4 tiles binary
  #                   = 8 NSSL 8 tiles netcdf
  #   fv3_io_layout_y : subdomain of restart files
  #   analysis_time : process obs used for this analysis date (YYYYMMDDHH)
  #   dataPath      : path of the radar reflectivity mosaic files.
  #
  #-----------------------------------------------------------------------
  #
  if [ ${BKTYPE} -eq 1 ]; then
    n_iolayouty=1
  else
    n_iolayouty=${IO_LAYOUT_Y}
  fi

cat << EOF > namelist.mosaic
   &setup
    tversion=1,
    analysis_time = ${YYYYMMDDHH},
    dataPath = './',
    fv3_io_layout_y=${n_iolayouty},
   /
EOF

  if [ ${RADAR_REF_THINNING} -eq 2 ]; then
    # heavy data thinning, typically used for EnKF
    precipdbzhorizskip=1
    precipdbzvertskip=2
    clearairdbzhorizskip=2
    clearairdbzvertskip=4
  else
    if [ ${RADAR_REF_THINNING} -eq 1 ]; then
      # light data thinning, typically used for hybrid EnVar
      precipdbzhorizskip=1
      precipdbzvertskip=1
      clearairdbzhorizskip=1
      clearairdbzvertskip=1
    else
      # no data thinning
      precipdbzhorizskip=0
      precipdbzvertskip=0
      clearairdbzhorizskip=0
      clearairdbzvertskip=0
    fi
  fi

cat << EOF > namelist.mosaic_netcdf
   &setup_netcdf
    output_netcdf = .true.,
    max_height = 11001.0,
    use_clear_air_type = .true.,
    precip_dbz_thresh = 10.0,
    clear_air_dbz_thresh = 5.0,
    clear_air_dbz_value = 0.0,
    precip_dbz_horiz_skip = ${precipdbzhorizskip},
    precip_dbz_vert_skip = ${precipdbzvertskip},
    clear_air_dbz_horiz_skip = ${clearairdbzhorizskip},
    clear_air_dbz_vert_skip = ${clearairdbzvertskip},
   /
EOF
  #
  #-----------------------------------------------------------------------
  #
  # Run the radar refl process.
  #
  #-----------------------------------------------------------------------
  #
  ${APRUN} "${EXECrrfs}"/${pgm} >>"${pgmout}" 2>errfile
  export err=$?; err_chk
  if [ -f "${shared_output_data}"/rrfs.t"${HH}"z.RefInGSI3D.bin."${bigmin}" ] && [ -s "${DATA}"/"${bigmin}"/RefInGSI3D.dat ]; then
    rm -f "${shared_output_data}"/rrfs.t"${HH}"z.RefInGSI3D.bin."${bigmin}"
  fi
  cpreq "${DATA}"/"${bigmin}"/RefInGSI3D.dat "${shared_output_data}"/rrfs.t"${HH}"z.RefInGSI3D.bin."${bigmin}"
  cpreq -p RefInGSI3D.dat  "${COMOUT_ANALYSIS}"/rrfs.t"${HH}"z.RefInGSI3D.bin."${bigmin}"
  if [ -f "${shared_output_data}"/Gridded_ref.nc ] && [ -s "${DATA}"/"${bigmin}"/Gridded_ref.nc ]; then
    rm -f "${shared_output_data}"/Gridded_ref.nc
  fi
  cpreq "${DATA}"/"${bigmin}"/Gridded_ref.nc "${shared_output_data}"/Gridded_ref.nc
  cpreq -p Gridded_ref.nc "${COMOUT_ANALYSIS}"/Gridded_ref.nc
  if [ -f "${shared_output_data}"/rrfs.t"${HH}"z.Gridded_ref.nc."${bigmin}" ] && [ -s "${DATA}"/"${bigmin}"/Gridded_ref.nc ]; then
    rm -f "${shared_output_data}"/rrfs.t"${HH}"z.Gridded_ref.nc."${bigmin}"
  fi
  cpreq "${DATA}"/"${bigmin}"/Gridded_ref.nc "${shared_output_data}"/rrfs.t"${HH}"z.Gridded_ref.nc."${bigmin}"
  cpreq -p Gridded_ref.nc "${COMOUT_ANALYSIS}"/rrfs.t"${HH}"z.Gridded_ref.nc."${bigmin}"

  # Convert the gridded reflectivity to IODA for the JEDI analyses, which read
  # ioda_mrms_refl.nc from the analysis COM directory. JEDI warns and goes on
  # without the file, so a failed conversion does not stop the cycle.
  if [ "${DO_IODA_MRMS}" = "TRUE" ]; then
    shopt -s nullglob
    dirs=("${RDASAPP_DIR}"/build/lib/python3.*)
    PYIODALIB=${dirs[0]}
    shopt -u nullglob
    export PYTHONPATH="${PYIODALIB}:${PYIODALIB}/site-packages:${PYTHONPATH:-}"
    if [ "${MACHINE}" = "WCOSS2" ]; then
      # pyioda/pyiodaconv are built with RDASApp's python 3.11, not the job's python 3.12,
      # so run the converter in a subshell with RDASApp's own build environment.
      ( set +x
        type module >/dev/null 2>&1 || source /etc/profile
        module reset >/dev/null 2>&1
        module use "${RDASAPP_DIR}/modulefiles"
        module load RDAS/wcoss2.intel >/dev/null 2>&1 || { echo "WARNING: module load RDAS/wcoss2.intel failed"; exit 1; }
        export LD_LIBRARY_PATH="${RDASAPP_DIR}/build/lib64:${LD_LIBRARY_PATH}"
        export PYTHONPATH="${PYIODALIB}:${PYIODALIB}/site-packages:${PYTHONPATH:-}"
        set -x
        which python3; python3 --version; echo "PYTHONPATH=${PYTHONPATH}"
        python3 "${USHrrfs}"/MRMS2ioda.py -i ./Gridded_ref.nc -c "${YYYY}-${MM}-${DD}T${HH}:${bigmin}:00" -o ioda_mrms_refl.nc )
    else
      python "${USHrrfs}"/MRMS2ioda.py -i ./Gridded_ref.nc -c "${YYYY}-${MM}-${DD}T${HH}:${bigmin}:00" -o ioda_mrms_refl.nc
    fi
    if [ -s ioda_mrms_refl.nc ]; then
      cpreq -p ioda_mrms_refl.nc "${COMOUT_ANALYSIS}"/ioda_mrms_refl.nc
    else
      echo "WARNING: no IODA MRMS file made for loop ${bigmin}"
    fi
  fi
done # done with the bigmin for-loop
#
#-----------------------------------------------------------------------
#
# Print message indicating successful completion of script.
#
#-----------------------------------------------------------------------
#
print_info_msg "
========================================================================
RADAR REFL PROCESS completed successfully!!!

Exiting script:  \"${scrfunc_fn}\"
In directory:    \"${scrfunc_dir}\"
========================================================================"
