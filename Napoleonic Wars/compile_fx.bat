@echo off
rem Napoleonic Wars ships its own effect and builds it with partial precision and /O3.
rem The shader model 3 build keeps those same flags on purpose: the source is written around
rem half precision, and dropping it would change the module picture rather than port it.
rem Anything added here that computes in WORLD coordinates in the pixel shader is the first
rem thing to suspect if it ever looks coarser than the same feature does in Native.
rem Keep these flags: the module source is written around half precision.
rem
rem mb_wse2_2a/2b.fxo is the name WSE2 looks for, and it is preferred over the module's
rem own mb_2a.fxo, so the module files are left exactly as they are - nothing to overwrite
rem and nothing to back up. A WSE2 release lays these down itself, in
rem Modules\Napoleonic Wars, alongside the pairing table.
rem The compiler lives in the repository root, one level up.
pushd "%~dp0"
"%~dp0..\fxc.exe" /D PS_2_X=ps_2_a /Gpp /O3 /T fx_2_0 /Fo mb_wse2_2a.fxo mbsrc.fx
"%~dp0..\fxc.exe" /D PS_2_X=ps_2_b /Gpp /O3 /T fx_2_0 /Fo mb_wse2_2b.fxo mbsrc.fx
"%~dp0..\fxc.exe" /D SHADER_MODEL_3 /Gpp /O3 /T fx_2_0 /Fo mb_wse2_3_0.fxo mbsrc.fx
rem The depth pre-pass for this module. One build, shader model 2 throughout, because every
rem shader in it writes a distance and nothing else, and no partial precision either - a depth
rem is the one thing in this repository that must not be computed in half.
rem
rem It carries this module's own wind, copied out of mbsrc.fx above, because the pre-pass has to
rem put a plant where the frame puts it. The two have to be touched together: change a wind
rem expression in mbsrc.fx and the silhouette written here stops matching the plant drawn there.
"%~dp0..\fxc.exe" /T fx_2_0 /Fo earlyz_wse2.fxo earlyz_wse2.fx
popd
pause
