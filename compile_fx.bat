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

rem The depth pre-pass. One build, shader model 2 throughout, because every shader in it
rem writes a distance and nothing else. It belongs to WSE2 under its own name, so it
rem overwrites neither the game's earlyZ.fxo nor a module's - and a module that ships its
rem own keeps it. The wind expression inside has to stay identical to calc_flora_wind in
rem mbsrc.fx: the two displace the same plant, one for the frame and one for the depth
rem texture, and a term that differs leaves the silhouette lagging. That is why the two
rem files live in one repository and build from one script.
"%~dp0fxc.exe" /T fx_2_0 /Fo earlyz_wse2.fxo earlyz_wse2.fx
popd
pause
