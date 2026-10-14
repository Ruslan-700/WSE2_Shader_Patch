@echo off
rem Napoleonic Wars ships its own effect and builds it with partial precision and /O3.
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
popd
pause
