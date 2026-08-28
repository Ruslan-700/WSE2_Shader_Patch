@echo off
rem Viking Conquest ships its effect compiled and saved under the name mb.fx, and the
rem engine looks for <module>\mb.fx before any .fxo - so the drop-in replacement has to
rem carry that name too. The module built it with PS_2_X = ps_2_a and served both pixel
rem shader profiles from it; this keeps that choice, so copying the result over the
rem module file is all that is needed.
rem The compiler lives in the repository root, one level up.
pushd "%~dp0"
"%~dp0..\fxc.exe" /D PS_2_X=ps_2_a /T fx_2_0 /Fo mb.fx mbsrc.fx

rem To give ps_2_b hardware a build of its own instead, produce the pair below and
rem delete the module mb.fx so the engine falls through to it:
rem "%~dp0..\fxc.exe" /D PS_2_X=ps_2_a /T fx_2_0 /Fo mb_2a.fxo mbsrc.fx
rem "%~dp0..\fxc.exe" /D PS_2_X=ps_2_b /T fx_2_0 /Fo mb_2b.fxo mbsrc.fx
popd
pause
