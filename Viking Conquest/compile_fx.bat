@echo off
rem Viking Conquest ships its own effect COMPILED and saved under the name mb.fx - that is
rem why .gitattributes marks that file binary, the extension does not say what it is.
rem
rem mb_wse2_2a/2b.fxo is the name WSE2 looks for, and it is preferred over the module's own
rem mb.fx, so the module file is left exactly as it is - nothing to overwrite and nothing
rem to back up. A WSE2 release lays these down itself, in Modules\Viking Conquest.
rem
rem The module built only a ps_2_a effect and served both pixel shader profiles from it.
rem Both profiles are built here, so ps_2_b-only hardware gets an effect meant for it
rem instead of a ps_2_a one.
rem The compiler lives in the repository root, one level up.
pushd "%~dp0"
"%~dp0..\fxc.exe" /D PS_2_X=ps_2_a /T fx_2_0 /Fo mb_wse2_2a.fxo mbsrc.fx
"%~dp0..\fxc.exe" /D PS_2_X=ps_2_b /T fx_2_0 /Fo mb_wse2_2b.fxo mbsrc.fx
"%~dp0..\fxc.exe" /D SHADER_MODEL_3 /T fx_2_0 /Fo mb_wse2_3_0.fxo mbsrc.fx
popd
pause
