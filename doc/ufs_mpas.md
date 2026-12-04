# Running UFS-MPAS in wx-workflow

`FCST_MODEL=ufs_mpas` replaces `atmosphere_model.x` in the `fcst` task with the UFS Weather
Model built with the MPAS dynamical core and CCPP physics (`APP=ATMMPAS`), from
`sorc/ufs-weather-model` (dustinswales/ufs-weather-model, branch `feature/rrfsv2_workflow`).
Everything upstream of the forecast (ungrib, `init_atmosphere_model.x` ICs/LBCs, prep_ic,
prep_lbc) is unchanged.

## Build
```
cd sorc
./build.all noda ufs      # MPAS (still needed for ic/lbc), WPS, ... plus UFS-MPAS
# or, after a regular build:
./build.ufs
```
`build.ufs` checks out the submodule recursively, loads the UWM modulefile
`ufs_${MACHINE}.${UFS_COMPILER}`, builds with
`-DAPP=ATMMPAS -DCCPP_SUITES=${UFS_CCPP_SUITES:-MPAS_RRFSv2_alpha} -D32BIT=ON`, and installs
`exec/ufs_model.x` plus `exec/ufs_model.x.modulefile`. The fcst task loads that same
modulefile at run time (`workflow/sideload/launch.sh`).

`UFS_COMPILER` defaults to `gnu` where a GNU modulefile exists (hera, hercules, ursa, derecho),
the only combination the UWM ATMMPAS regression tests exercise, and to `intel` otherwise.
gaeac7 has no UWM modulefile.

## Run
Start from `workflow/exp/exp.conus12km_ufs_coldstartonly` and run `setup_rocoto.py` as usual.

| Variable | Default | Meaning |
|---|---|---|
| `FCST_MODEL` | `mpas` | `ufs_mpas` selects UFS-MPAS |
| `UFS_CCPP_SUITE` | `MPAS_RRFSv2_alpha` | CCPP suite (must be compiled in) |
| `UFS_DT_ATMOS` | `FCST_DT` | physics step (s); multiple of `FCST_DT` (dycore step) |
| `UFS_INPUTDATA_ROOT` | per machine, `.../UFS-WM_RT/NEMSfv3gfs/input-data-20260617` | FV3_fix, MERRA2 aerosol, TEMPO tables |
| `UFS_CONSTITUENTS_XML` | `parm/ufs_mpas/constituents.xml` | advected tracers |
| `UFS_STREAM_LIST_DIR` | unset (write all fields) | `stream_list.atmosphere.{output,diag_phys,restart}` |
| `UFS_FHZERO` | `HISTORY_INTERVAL` | bucket reset interval (h) |
| `UFS_PIO_TYPENAME`, `UFS_PIO_NETCDF_FORMAT` | `PNETCDF`, `64BIT_DATA` | output I/O |
| `UFS_MPAS_DO_POST` | `false` | allow mpassit/upp (see gaps) |
| `UFS_DEBUG` | `false` | UFSATM/CCPP debug prints |
| `UFS_LBC_FILE_LIST` | `false` | pass the hourly `lbc.*.nc` files to UFSATM as a list (`atmos_model_nml: lbc_filename = 'a.nc', 'b.nc', ...`) instead of concatenating them; needs a UFSATM whose `lbc_filename` accepts a list |

What `scripts/exrrfs_fcst_ufs.sh` does:
1. Copies `init.nc` to `ic.nc` and appends the mesh fields from
   `${MESH_NAME}.invariant.nc_L${nlev}_${prefix}` that `init.nc` lacks, because UFSATM reads the
   mesh, state and surface fields from one file. It then checks the fields UFS-MPAS needs,
   because UFSATM skips missing variables without failing.
2. Collects the `lbc.*.nc` files covering the forecast. By default it concatenates them along
   `Time` into `lbc.nc` and sets `lbc_filename = 'lbc.nc'`. With `UFS_LBC_FILE_LIST=true` it links
   them and lists them, in time order, in `lbc_filename`.
3. Links fix files: `fix/physics/${PHYSICS_SUITE}` (LANDUSE.TBL, ...), UFS `FV3_fix`,
   `fix_co2_proj`, MERRA2 `aeroclim.mMM.nc` + optics LUTs, TEMPO tables, and the ugwp oro data.
4. Builds `input.nml`, `model_configure` and `ufs.configure` from `parm/ufs_mpas/`. The dynamics
   settings mirror `parm/hrrrv5/namelist.atmosphere`; the physics settings mirror UWM's
   `control_rrfs_mpas` regression test.
5. Pre-links `history.<t>.nc` and `diag_phys.<t>.nc` into the umbrella directory as
   `history.<t>.nc` / `diag.<t>.nc`. A background watcher writes `*.done` markers as each output
   time completes.
6. Fails the task if the exit code is non-zero, if any expected history file is missing, or if
   `mpas_err.log` reports a critical error (UFSATM can `stop` with exit code 0).

## Current limitations
- **Cold start only.** UFSATM never opens a restart file (`pioid_restart`) and writes no
  `mpasout`. `config.base` therefore forces `DO_CYC`, `DO_SPINUP`, `DO_JEDI`, `DO_IODA`,
  `DO_RADAR_REF`, `DO_NONVAR_CLOUD_ANA`, `DO_RECENTER`, `DO_BLENDING`, `DO_CHEMISTRY`, `DO_RTMA`
  and `DO_HOFX` to false, and sets `MPASOUT_INTERVAL=none`.
- **Post is off by default.** `mpassit` aborts on any missing variable. UFS-MPAS history and
  diag_phys files lack, among others, `xtime` (history), `zgrid`, `u10`/`v10`, `th2m`, `xland`,
  `snow*`, `tslb`/`smois`/`sh2o`, `zs`/`dzs`, the max/mean diagnostics (UH, wind, reflectivity
  max) and `swddir`/`swddni`/`swddif`/`olrtoa` (`fix/mpassit/*list`).
- **f000 output.** `output_fh` always starts with 0, so history/diag files are written at f000 as
  well. This needs a UFSATM that writes requested output before the first step; older builds never
  match hour 0, and the unmatched 0 blocks all later output. The f000 diag file holds physics
  diagnostics from before any physics has run, so most of its fields are zero.
- **Constituents.** `parm/ufs_mpas/constituents.xml` lists qv qc qr qi qs qg nc ni nr nwfa nifa
  o3mr (TEMPO aerosol-aware, not hail-aware). Check it against the file used for the UWM RTs.
- Only `sf_ruc` (lsm=3) is accepted, matching the suite. `FCST_CONVECTION_SCHEME` is ignored.
- `restart_fh` defaults to the end of the forecast, because UFSATM expects at least one
  restart time.
