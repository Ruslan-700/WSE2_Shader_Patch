@echo off
rem The retail Warband shader source with the skinned face and simple shading
rem techniques added. Builds the pair the engine picks between by pixel shader profile.
pushd "%~dp0"
"%~dp0fxc.exe" /D PS_2_X=ps_2_a /T fx_2_0 /Fo mb_2a.fxo mbsrc.fx
"%~dp0fxc.exe" /D PS_2_X=ps_2_b /T fx_2_0 /Fo mb_2b.fxo mbsrc.fx
popd
pause
