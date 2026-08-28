@echo off
rem Napoleonic Wars ships its own effect and builds it with partial precision and /O3.
rem Keep these flags: the module source is written around half precision.
rem The compiler lives in the repository root, one level up.
pushd "%~dp0"
"%~dp0..\fxc.exe" /D PS_2_X=ps_2_a /Gpp /O3 /T fx_2_0 /Fo mb_2a.fxo mbsrc.fx
"%~dp0..\fxc.exe" /D PS_2_X=ps_2_b /Gpp /O3 /T fx_2_0 /Fo mb_2b.fxo mbsrc.fx
popd
pause
