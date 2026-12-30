#!/bin/bash
set -x

#-----------------------------------------------------------------------
# RRFS det and ensf post job manager
# 00 | 06 | 12 | 18:
#   det_post_long && ensf_post
# Other cycles:
#   det_post
#-----------------------------------------------------------------------

#-----------------------------------------------------------------------
# Configure cycle dependency switch
#-----------------------------------------------------------------------

# FV3 writes the hour-0 entry of output_fh at its first time step, named by that step's valid
# time, so the array key for it follows DT_ATMOS rather than the 36 s the NA 3 km grid uses.
# Set before the branches below, because each needs it; defaulting to 36 leaves existing
# configurations byte-for-byte unchanged.
# Unlike the other ex-scripts, neither this one nor its J-job sources workflow.conf, so DT_ATMOS
# is not in the environment at all and the default below would silently win. Source it here.
source "${FIXrrfs}"/workflow/"${WGF}"/workflow.conf

# The retro definition keeps this manager even for shortened deterministic forecasts.
# Match the forecast's per-cycle length and the post tasks retained in simplify.py.
if [[ ${RETRO:-NO} == YES && ${WGF} == det ]]; then
  last_hour=${FCST_LEN_HRS_CYCLES[10#${cyc}]:-}
  suffix=""
  max_hour=18
  if (( 10#${cyc} % 6 == 0 )); then
    suffix="_long"
    max_hour=84
  fi
  if [[ ! $last_hour =~ ^[0-9]+$ ]] || (( 10#$last_hour < 1 || 10#$last_hour > max_hour )); then
    echo "Invalid FCST_LEN_HRS_CYCLES for ${cyc}Z: ${last_hour}" >&2
    exit 1
  fi
  last_hour=$((10#$last_hour))
  pending=()
  for ((h=0; h<=last_hour; h++)); do
    printf -v hour '%03d' "$h"
    if (( h > 0 )); then
      pending+=("f${hour}-00-00")
    elif [[ ${DT_ATMOS:-36} == 36 ]]; then
      pending+=("f000-00-36")
    fi
    if [[ ${RUN_SUBHOURLY_POST:-TRUE} != FALSE ]] && (( h < last_hour && h < 18 )); then
      pending+=("f${hour}-15-00" "f${hour}-30-00" "f${hour}-45-00")
    fi
  done

  output=${umbrella_forecast_data_base}/output
  idle=0
  while (( ${#pending[@]} )); do
    for index in "${!pending[@]}"; do
      stamp=${pending[index]}
      [[ -s "$output/log.atm.$stamp" ]] || continue
      ecflow_client --event "release_det_post_${stamp//-/_}${suffix}" || exit 1
      unset 'pending[index]'
      idle=0
    done
    (( ${#pending[@]} )) || break
    if (( idle >= SLEEP_TIME )); then
      echo "No new FV3 output in $output for ${idle}s. Still waiting for ${pending[*]}" >&2
      exit 1
    fi
    sleep "$SLEEP_INT"
    idle=$((idle + SLEEP_INT))
  done
  exit 0
fi

first_subh=$( printf "%02d%02d" $(( ${DT_ATMOS:-36} / 60 )) $(( ${DT_ATMOS:-36} % 60 )) )

# scan switches
if [ "${WGF}" == "det" ]; then
  scan_release_ensf_post="NO"
  scan_release_firewx_post="NO"
  if [[ "${cyc}" =~ ^(00|06|12|18)$ ]]; then
    scan_release_det_post_long="YES"
    scan_release_det_post="NO"

    for fhr in $(seq 0 84); do
      fhr_2d=$( printf "%02d" "${fhr}" )
      fhr_3d=$( printf "%03d" "${fhr}" )
      if [ $((fhr)) -le 17 ]; then
        for sub_fhr in 00 15 30 45; do
          if [ "${fhr_2d}" == "00" ] && [ ${sub_fhr} == "00" ]; then
            # FV3 writes the hour-0 entry of output_fh at its first time step, named by valid time,
            # and only does so at the 36 s NA step; with a longer step it writes no hour-0 file at
            # all. Registering one then would leave this manager waiting 900 s for a file that is
            # never produced, so skip it and let the matching post task be completed in the def.
            if [ "${DT_ATMOS:-36}" != "36" ]; then continue; fi
            array_element_scan_release_det_post_long[${fhr}${first_subh}]="NO"
          else
            array_element_scan_release_det_post_long[${fhr}${sub_fhr}00]="NO"
          fi
        done
      else
        array_element_scan_release_det_post_long[${fhr}0000]="NO"
      fi
    done
  else
    scan_release_det_post_long="NO"
    scan_release_det_post="YES"

    for fhr in $(seq 0 18); do
      fhr_2d=$( printf "%02d" "${fhr}" )
      fhr_3d=$( printf "%03d" "${fhr}" )
      if [ $((fhr)) -le 17 ]; then
        for sub_fhr in 00 15 30 45; do
          if [ "${fhr_2d}" == "00" ] && [ ${sub_fhr} == "00" ]; then
            # FV3 writes the hour-0 entry of output_fh at its first time step, named by valid time,
            # and only does so at the 36 s NA step; with a longer step it writes no hour-0 file at
            # all. Registering one then would leave this manager waiting 900 s for a file that is
            # never produced, so skip it and let the matching post task be completed in the def.
            if [ "${DT_ATMOS:-36}" != "36" ]; then continue; fi
            array_element_scan_release_det_post[${fhr}${first_subh}]="NO"
          else
            array_element_scan_release_det_post[${fhr}${sub_fhr}00]="NO"
          fi
        done
      else
        array_element_scan_release_det_post[${fhr}0000]="NO"
      fi
    done
  fi
elif [ "${WGF}" == "ensf" ]; then
  scan_release_ensf_post="YES"
  scan_release_firewx_post="NO"
  scan_release_det_post_long="NO"
  scan_release_det_post="NO"

  for mem in $(seq 1 5); do
    for fhr in $(seq 0 60); do
      fhr_3d=$( printf "%03d" "${fhr}" )
      memuse=$( printf "%03d" "${mem}" )
      search_str=${memuse}${fhr_3d}00
      array_element_scan_release_ensf_post[$((10#${search_str}))]="NO"
    done
  done
elif [ "${WGF}" == "firewx" ]; then
  scan_release_firewx_post="YES"
  scan_release_ensf_post="NO"
  scan_release_det_post_long="NO"
  scan_release_det_post="NO"

  for fhr in $(seq 0 36); do
    array_element_scan_release_firewx_post[fhr]="NO"
  done
else
  err_exit "FATAL ERROR: WGF is not set."
fi

SLEEP_LOOP_MAX=`expr "${SLEEP_TIME}" / "${SLEEP_INT}"`
#-----------------------------------------------------------------------
# Process files and directories level dependency scan
#-----------------------------------------------------------------------

proceed_trigger_scan="YES"
ic=1
while [ ${proceed_trigger_scan} == "YES" ]; do
  proceed_trigger_scan="NO"

  #### release_det_post_long
  if [ "${scan_release_det_post_long}" == "YES" ]; then
    echo "Proceeding with scan_release_det_post_long"
    source_file_found="YES"
    umbrella_forecast_data=${umbrella_forecast_data_base}/output
    # fhr cover 000~084
    for fhr in $(seq 0 84); do
      fhr_2d=$( printf "%02d" "${fhr}" )
      fhr_3d=$( printf "%03d" "${fhr}" )

      # 000~017 have every 15 minutes
      if [ $((fhr)) -le 17 ]; then
        for sub_fhr in 00 15 30 45; do
          # check for f000-00-36
          if [ "${fhr}" -eq 0 ] && [ ${sub_fhr} == "00" ] && \
             [ "${array_element_scan_release_det_post_long[${fhr}${first_subh}]}" == "NO" ]; then
            if [ -s "${umbrella_forecast_data}/log.atm.f${fhr_3d}-${sub_fhr}-36" ]; then
              array_element_scan_release_det_post_long[${fhr}${first_subh}]="found"
              ecflow_client --event release_det_post_f"${fhr_3d}"_00_36_long
              ic=1
            else
              source_file_found="NO"
            fi
            continue
          else # from f000-15-00 to f017-45-00
            if [ "${array_element_scan_release_det_post_long[${fhr}${sub_fhr}00]}" == "NO" ]; then
              if [ -s "${umbrella_forecast_data}/log.atm.f${fhr_3d}-${sub_fhr}-00" ]; then
                array_element_scan_release_det_post_long[${fhr}${sub_fhr}00]="found"
                ecflow_client --event release_det_post_f"${fhr_3d}"_${sub_fhr}_00_long
                ic=1
                continue
              else
                source_file_found="NO"
              fi
            fi
          fi
        done
      else # f018-00-00 and beyong. Starting from f018, no sub hour data.
        if [ "${array_element_scan_release_det_post_long[${fhr}0000]}" == "NO" ]; then
          if [ -s "${umbrella_forecast_data}/log.atm.f${fhr_3d}-00-00" ]; then
            array_element_scan_release_det_post_long[${fhr}0000]="found"
            ecflow_client --event release_det_post_f"${fhr_3d}"_00_00_long
            ic=1
            continue
          else
            source_file_found="NO"
          fi
        fi
      fi
    done
    if [ ${source_file_found} == "YES" ]; then
      scan_release_det_post_long="NO"
    else
      proceed_trigger_scan="YES"
    fi
  fi
  #### release_det_post_long

  #### release_det_post
  if [ "${scan_release_det_post}" == "YES" ]; then
    echo "Proceeding with scan_release_det_post"
    source_file_found="YES"
    umbrella_forecast_data=${umbrella_forecast_data_base}/output
    # fhr cover 000~018
    for fhr in $(seq 0 18); do
      fhr_2d=$( printf "%02d" "${fhr}" )
      fhr_3d=$( printf "%03d" "${fhr}" )

      # 000~017 have every 15 minutes
      if [ $((fhr)) -le 17 ]; then
        for sub_fhr in 00 15 30 45; do
          # check for f000-00-36
          if [ "${fhr}" -eq 0 ] && [ ${sub_fhr} == "00" ] && \
             [ "${array_element_scan_release_det_post[${fhr}${first_subh}]}" == "NO" ]; then
            if [ -s "${umbrella_forecast_data}/log.atm.f${fhr_3d}-${sub_fhr}-36" ]; then
              array_element_scan_release_det_post[${fhr}${first_subh}]="found"
              ecflow_client --event release_det_post_f"${fhr_3d}"_00_36
              ic=1
            else
              source_file_found="NO"
            fi
            continue
          else # from f000-15-00 to f017-45-00
            if [ "${array_element_scan_release_det_post[${fhr}${sub_fhr}00]}" == "NO" ]; then
              if [ -s "${umbrella_forecast_data}/log.atm.f${fhr_3d}-${sub_fhr}-00" ]; then
                array_element_scan_release_det_post[${fhr}${sub_fhr}00]="found"
                ecflow_client --event release_det_post_f"${fhr_3d}"_${sub_fhr}_00
                ic=1
                continue
              else
                source_file_found="NO"
              fi
            fi
          fi
        done
      else # f018-00-00
        if [ "${array_element_scan_release_det_post[${fhr}0000]}" == "NO" ]; then
          if [ -s "${umbrella_forecast_data}/log.atm.f${fhr_3d}-00-00" ]; then
            array_element_scan_release_det_post[${fhr}0000]="found"
            ecflow_client --event release_det_post_f"${fhr_3d}"_00_00
            ic=1
            continue
          else
            source_file_found="NO"
          fi
        fi
      fi
    done
    if [ ${source_file_found} == "YES" ]; then
      scan_release_det_post="NO"
    else
      proceed_trigger_scan="YES"
    fi
  fi
  #### release_det_post

  #### release_ensf_post
  if [ "${scan_release_ensf_post}" == "YES" ]; then
    echo "Proceeding with scan_release_ensf_post"
    source_file_found="YES"
    # mems 1-5
    for mem in $(seq 1 5); do
      memuse=$( printf "%03d" "${mem}" )
      umbrella_forecast_data=${umbrella_forecast_data_base}/m${memuse}/output/
    # fhr cover 000~060
      for fhr in $(seq 0 60); do
        fhr_3d=$( printf "%03d" "${fhr}" )
        if [ -s "${umbrella_forecast_data}/log.atm.f${fhr_3d}" ]; then
          search_str=${memuse}${fhr_3d}00
          if [ "${array_element_scan_release_ensf_post[$((10#${search_str}))]}" == "NO" ]; then
            array_element_scan_release_ensf_post[$((10#${search_str}))]="found"
            ecflow_client --event release_ensf_post_mem"${memuse}"_f"${fhr_3d}"
            ic=1
            continue
          fi
        else
          source_file_found="NO"
        fi
      done
    done
    if [ ${source_file_found} == "YES" ]; then
      scan_release_ensf_post="NO"
    else
      proceed_trigger_scan="YES"
    fi
  fi
  #### release_ensf_post

  #### release_firewx_post
  if [ "${scan_release_firewx_post}" == "YES" ]; then
    echo "Proceeding with scan_release_firewx_post"
    source_file_found="YES"
    umbrella_forecast_data=${umbrella_forecast_data_base}/output/
    # fhr cover 000~036
    for fhr in $(seq 0 36); do
      fhr_3d=$( printf "%03d" "${fhr}" )
      if [ -s "${umbrella_forecast_data}/log.atm.f${fhr_3d}" ]; then
        if [ "${array_element_scan_release_firewx_post[${fhr}]}" == "NO" ]; then
          array_element_scan_release_firewx_post[fhr]="found"
          ecflow_client --event release_firewx_post_f"${fhr_3d}"
          ic=1
          continue
        fi
      else
        source_file_found="NO"
      fi
    done
    if [ ${source_file_found} == "YES" ]; then
      scan_release_firewx_post="NO"
    else
      proceed_trigger_scan="YES"
    fi
  fi
  #### release_firewx_post

  #### sleep and wait
  # The counter, ic, is reset when a new log file arrives.
  if [ "${ic}" -eq "${SLEEP_LOOP_MAX}" ]; then
    echo " *** FATAL ERROR: ${cyc}z ${WGF} forecast output files not available after ${SLEEP_TIME} seconds."
    echo " *** Check ${umbrella_forecast_data}"
      export err=9
      err_chk
  fi

  if [ ${proceed_trigger_scan} == "YES" ]; then
    ic=`expr "${ic}" + 1`
    sleep "${SLEEP_INT}"
  fi
done                 # proceed_trigger_scan
