@echo off
rem The retail Warband shader source with the skinned face and simple shading
rem techniques added. Builds the three effects the engine picks between: the shader
rem model 2 pair, chosen by pixel shader profile, and the shader model 3 build, which
rem is preferred on hardware that takes it and ignored everywhere else.
rem
rem mb_wse2_2a/2b.fxo is the name WSE2 looks for. It belongs to WSE2, so it overwrites
rem nothing the game shipped: drop it in the Warband folder and the engine prefers it over
rem mb_2a.fxo by itself - nothing to install, nothing to back up. Setting bUseWSE2Effect
rem to false in rgl_config.ini ignores it again; EffectShaderModel there forces one
rem shader model or the other instead of letting the hardware decide.
pushd "%~dp0"
"%~dp0fxc.exe" /D PS_2_X=ps_2_a  /T fx_2_0 /Fo mb_wse2_2a.fxo mbsrc.fx
"%~dp0fxc.exe" /D PS_2_X=ps_2_b  /T fx_2_0 /Fo mb_wse2_2b.fxo mbsrc.fx
"%~dp0fxc.exe" /D SHADER_MODEL_3 /T fx_2_0 /Fo mb_wse2_3_0.fxo mbsrc.fx
popd
pause
