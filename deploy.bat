@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem Oracle 26ai / MOSIP masterdata, fresh install or seed only.
rem Usage: deploy.bat "C:\path\to\admin-services-production"
rem Use the dst-ora-1.3.1-production branch; do not copy this file into admin-services.
rem The source may be the repository root or its db_scripts\mosip_master directory.
rem Remote connection details are entered locally, never stored in the repository.
set "CONTAINER=oracle26ai"
set "PDB_SERVICE=FREEPDB1"
set "DOCKER_DB_PORT=1521"
if not defined SQLPLUS_HOME set "SQLPLUS_HOME=C:\oracle\instantclient"
set "NLS_LANG=AMERICAN_AMERICA.AL32UTF8"

set "RESULT=1"
set "WORK="
set "REMOTE="
set "REMOTE_CREATED="
set "LOCAL_CREATED="
set "ADMIN_SOURCE=%~1"
if not defined ADMIN_SOURCE set /p "ADMIN_SOURCE=Path to the admin-services production checkout: "
if not defined ADMIN_SOURCE goto finish
set "ADMIN_SOURCE=%ADMIN_SOURCE:"=%"
if exist "%ADMIN_SOURCE%\db_scripts\mosip_master\ddl.sql" set "ADMIN_SOURCE=%ADMIN_SOURCE%\db_scripts\mosip_master"
pushd "%ADMIN_SOURCE%" || goto finish

for %%F in (db.sql role_dbuser.sql ddl.sql grants.sql dml.sql) do (
    if not exist "%%F" (
        echo Missing %%F. Provide the admin-services production checkout.
        goto cleanup
    )
)
if not exist "ddl\master-app_detail.sql" (
    echo Missing ddl directory.
    goto cleanup
)

findstr /C:"seed_manifest.lst" dml.sql >nul
if errorlevel 1 (
    echo The source does not contain the CSV-driven Oracle DML script.
    goto cleanup
)
echo.
echo MOSIP masterdata - Oracle 26ai ^(production branch^)
echo Source: "%CD%"
echo 1. Direct Oracle - Windows SQL*Plus ^(enter host, port, and service^)
echo 2. Local Oracle Docker container: %CONTAINER% / %PDB_SERVICE%
choice /C 12 /N /M "Select connection method [1/2]: "
if errorlevel 3 goto cleanup
if not errorlevel 1 goto cleanup
if errorlevel 2 goto docker
goto native

:docker
set "METHOD=DOCKER"
set "CONNECT=//127.0.0.1:%DOCKER_DB_PORT%/%PDB_SERVICE%"
where docker.exe >nul 2>&1
if errorlevel 1 (
    echo Docker CLI not found. Start Docker or select Windows SQL*Plus.
    goto cleanup
)
docker exec "%CONTAINER%" sqlplus -v
if errorlevel 1 (
    echo Oracle container is not running or SQL*Plus is unavailable.
    echo Check: docker ps
    goto cleanup
)
docker exec "%CONTAINER%" sh -c "command -v sqlldr"
if errorlevel 1 (
    echo SQL*Loader is unavailable in the Oracle container.
    goto cleanup
)
goto menu

:native
set "METHOD=NATIVE"
if exist "%SQLPLUS_HOME%\sqlplus.exe" set "PATH=%SQLPLUS_HOME%;%PATH%"
for /D %%F in ("%SQLPLUS_HOME%\instantclient_*") do if exist "%%F\sqlplus.exe" set "PATH=%%F;%PATH%"
where sqlplus.exe >nul 2>&1
if errorlevel 1 (
    echo SQL*Plus not found. Install Oracle Instant Client Basic and SQL*Plus.
    echo Extract both packages into %SQLPLUS_HOME% or add sqlplus.exe to PATH.
    goto cleanup
)

where sqlldr.exe >nul 2>&1
if errorlevel 1 (
    echo SQL*Loader not found. Extract the matching Oracle Instant Client Tools package into the same Instant Client directory as SQL*Plus.
    goto cleanup
)

set "DB_HOST="
set "DB_PORT=1521"
set "DB_SERVICE="
set /p "DB_HOST=Oracle database host: "
set /p "DB_PORT=Oracle listener port [1521]: "
set /p "DB_SERVICE=Oracle PDB service name: "
powershell.exe -NoProfile -Command "if ($env:DB_HOST -notmatch '^[A-Za-z0-9.-]+$' -or $env:DB_PORT -notmatch '^[0-9]{1,5}$' -or $env:DB_SERVICE -notmatch '^[A-Za-z0-9._-]+$') { exit 1 }; if ([int]$env:DB_PORT -lt 1 -or [int]$env:DB_PORT -gt 65535) { exit 1 }"
if errorlevel 1 (
    echo Invalid host, port, or service name. No database connection attempted.
    goto cleanup
)
set "CONNECT=//%DB_HOST%:%DB_PORT%/%DB_SERVICE%"

:menu
echo.
echo Target: %CONNECT%
echo 1. Fresh install: create master/masteruser, create tables, grant access, insert data.
echo 2. Users exist, schema empty: create tables, grant access, insert data.
echo 3. All tables already exist: insert seed data only into empty seed tables.
choice /C 123 /N /M "Select mode [1/2/3]: "
if errorlevel 4 goto cleanup
if not errorlevel 1 goto cleanup
if errorlevel 3 goto seed
if errorlevel 2 goto existing
set "MODE=FRESH"
goto confirm

:existing
set "MODE=EXISTING"
goto confirm

:seed
set "MODE=SEED"

:confirm
echo.
echo Mode: %MODE%
echo No users or tables will be dropped. No existing data will be deleted.
echo Oracle DDL and SQL*Loader commit during deployment; if a step fails, inspect the database.
choice /C YN /N /M "Proceed with %CONNECT%? [Y/N]: "
if errorlevel 2 goto cleanup
if not errorlevel 1 goto cleanup

rem Prepare only temporary runner files; original SQL and CSVs are untouched.
set "WORK=%TEMP%\mosip-master-%RANDOM%-%RANDOM%"
if exist "%WORK%" (
    echo Temporary directory already exists. Run again.
    goto cleanup
)
mkdir "%WORK%" || goto cleanup
set "LOCAL_CREATED=1"
for %%F in (db.sql role_dbuser.sql ddl.sql grants.sql dml.sql) do (
    copy /Y "%%F" "%WORK%\%%F" >nul
    if errorlevel 1 goto cleanup
)
xcopy /E /I /Q /Y "ddl" "%WORK%\ddl" >nul
if errorlevel 1 goto cleanup
xcopy /E /I /Q /Y "dml" "%WORK%\dml" >nul
if errorlevel 1 goto cleanup

if "%MODE%"=="FRESH" call :make_system
if errorlevel 1 goto cleanup
call :make_owner
if errorlevel 1 goto cleanup

if "%METHOD%"=="NATIVE" goto run_native

rem Copy scripts into a temporary directory inside the running Oracle container.
set "REMOTE=/tmp/mosip-master-%RANDOM%-%RANDOM%"
docker exec "%CONTAINER%" mkdir "%REMOTE%"
if errorlevel 1 goto cleanup
set "REMOTE_CREATED=1"
docker cp "%WORK%\." "%CONTAINER%:%REMOTE%/"
if errorlevel 1 goto cleanup
docker exec "%CONTAINER%" test -f "%REMOTE%/owner.sql"
if errorlevel 1 goto cleanup

if not "%MODE%"=="FRESH" goto docker_owner
echo.
echo Log in as SYSTEM. Enter the new master and masteruser passwords when prompted.
docker exec -it -e "NLS_LANG=.AL32UTF8" -w "%REMOTE%" "%CONTAINER%" sqlplus -L "SYSTEM@%CONNECT%" @system.sql
if errorlevel 1 goto cleanup

:docker_owner
echo.
echo Log in as the lowercase master schema owner using its password.
docker exec -it -e "NLS_LANG=.AL32UTF8" -w "%REMOTE%" "%CONTAINER%" sqlplus -L "\"master\"@%CONNECT%" @owner.sql
if errorlevel 1 goto cleanup
goto load_seed

:run_native
pushd "%WORK%" || goto cleanup
if not "%MODE%"=="FRESH" goto native_owner
echo.
echo Log in as SYSTEM. Enter the new master and masteruser passwords when prompted.
sqlplus -L "SYSTEM@%CONNECT%" @system.sql
if errorlevel 1 goto native_failed

:native_owner
echo.
echo Log in as the lowercase master schema owner using its password.
sqlplus -L "\"master\"@%CONNECT%" @owner.sql
if errorlevel 1 goto native_failed
popd
goto load_seed

:load_seed
echo.
echo Load seed rows directly from the original CSV files using SQL*Loader.
powershell.exe -NoProfile -Command ^
    "$ErrorActionPreference='Stop'; Set-Location -LiteralPath $env:WORK; $remote=($env:METHOD -eq 'DOCKER');" ^
    "if($remote) { docker.exe cp ($env:CONTAINER+':'+$env:REMOTE+'/seed_manifest.lst') '.'; if($LASTEXITCODE -ne 0){throw 'Cannot retrieve seed manifest'} }" ^
    "$entries=@(Get-Content -LiteralPath 'seed_manifest.lst' | Where-Object { $_.Trim() }); $files=@(Get-ChildItem -LiteralPath 'dml' -Filter 'master-*.csv'); if($entries.Count -eq 0 -or $entries.Count -ne $files.Count){throw 'CSV manifest mismatch'};" ^
    "$expected=@{}; foreach($entry in $entries){ if($entry -notmatch '^([a-z_]+)\|([A-Za-z_,]+)$'){throw 'Invalid seed manifest'}; $table=$Matches[1]; $columns=$Matches[2]; $header=Get-Content -LiteralPath ('dml/master-'+$table+'.csv') -Encoding UTF8 -TotalCount 1; if($header -ine $columns){throw ('Unexpected CSV header: '+$table)}; $expected[$table]=@(Get-Content -LiteralPath ('dml/master-'+$table+'.csv') -Encoding UTF8).Count-1; if(-not $remote -and -not (Test-Path -LiteralPath ('seed_'+$table+'.ctl'))){throw ('Missing control file: '+$table)} }" ^
    "$password=[System.Net.NetworkCredential]::new('',(Read-Host 'Enter master schema password' -AsSecureString)).Password; if(-not $password){throw 'Password required'}; $OutputEncoding=[System.Text.UTF8Encoding]::new($false); $q=[char]34; $user='\'+$q+'master\'+$q+'@MOSIPDB';" ^
    "if($env:CONNECT -notmatch '^//([A-Za-z0-9.-]+):([0-9]{1,5})/([A-Za-z0-9._-]+)
    "function Invoke-Client($exe,$parameters){ if($remote){ $password | & docker.exe exec -i -e 'NLS_LANG=AMERICAN_AMERICA.AL32UTF8' -e ('TNS_ADMIN='+$env:REMOTE) -w $env:REMOTE $env:CONTAINER $exe @parameters } else { $password | & $exe @parameters }; if($LASTEXITCODE -ne 0){throw ($exe+' failed: '+$LASTEXITCODE)} }" ^
    "function Read-LoadLog($table){$log='seed_'+$table+'.log'; if($remote){$output=& docker.exe exec $env:CONTAINER cat ($env:REMOTE+'/'+$log); if($LASTEXITCODE -ne 0){throw 'Cannot read loader log'}; return ($output -join [Environment]::NewLine)}; return (Get-Content -LiteralPath $log -Raw -Encoding UTF8)}" ^
    "$verify=@('WHENEVER OSERROR EXIT FAILURE ROLLBACK','WHENEVER SQLERROR EXIT FAILURE ROLLBACK','SET SERVEROUTPUT ON','DECLARE n NUMBER;','BEGIN'); $total=0;" ^
    "foreach($entry in $entries){ $table=($entry -split '\|')[0]; Write-Host ('Loading master-'+$table+'.csv'); try { Invoke-Client 'sqlldr' @('parfile=seed_login.par',('control=seed_'+$table+'.ctl'),('log=seed_'+$table+'.log'),('bad=seed_'+$table+'.bad')) } catch { try { Write-Host (Read-LoadLog $table) } catch {}; throw }; $log=Read-LoadLog $table; $countMatches=[regex]::Matches($log,'(?im)^\s*(\d+)\s+Rows?\s+successfully loaded\.'); if($countMatches.Count -ne 1){throw ('Cannot verify SQL*Loader count for '+$table)}; $count=[int]$countMatches[0].Groups[1].Value; if($count -ne $expected[$table]){throw ('Source row count mismatch: '+$table+' expected '+$expected[$table]+' loaded '+$count)}; $total+=$count; $qualified=$q+'master'+$q+'.'+$q+$table+$q; $verify+=('  SELECT COUNT(*) INTO n FROM '+$qualified+';'); $verify+=('  IF n <> '+$count+' THEN RAISE_APPLICATION_ERROR(-20004,''Unexpected row count: '+$table+'''); END IF;') }" ^
    "$verify+=@('END;','/','@seed_finish.sql','EXIT FAILURE ROLLBACK'); Set-Content -LiteralPath 'seed_verify.sql' -Value $verify -Encoding Ascii; if($remote){docker.exe cp 'seed_verify.sql' ($env:CONTAINER+':'+$env:REMOTE+'/seed_verify.sql'); if($LASTEXITCODE -ne 0){throw 'Cannot copy verification script'}};" ^
    "Invoke-Client 'sqlplus' @('-L','-S',$user,'@seed_verify.sql'); Write-Host ('Verified '+$total+' CSV seed rows in '+$entries.Count+' tables.'); exit 0"
if errorlevel 1 goto cleanup
goto success

:native_failed
popd
goto cleanup

:success
set "RESULT=0"
echo.
echo SUCCESS: masterdata table and seed checks passed.
echo Expected: 63 application tables, 3 sequences, 1 materialized view.
echo Seed row counts verified against the CSV files.
goto cleanup

:cleanup
if not "%RESULT%"=="0" (
    if defined REMOTE_CREATED docker exec -w "%REMOTE%" "%CONTAINER%" sh -c "if test -f seed_controls.sql; then grep -E 'ORA-|SP2-|PLS-' seed_controls.sql || true; fi" 2>nul
    if defined LOCAL_CREATED if exist "%WORK%\seed_controls.sql" findstr /R /C:"ORA-" /C:"SP2-" /C:"PLS-" "%WORK%\seed_controls.sql"
)
if defined REMOTE_CREATED docker exec "%CONTAINER%" rm -rf "%REMOTE%" >nul 2>&1
if defined LOCAL_CREATED rmdir /S /Q "%WORK%" >nul 2>&1
popd
goto finish

:finish
if not "%RESULT%"=="0" (
    echo.
    echo Deployment stopped or cancelled. Review the messages above.
    echo No automatic database cleanup was attempted.
    echo Do not rerun DDL on a partially created schema or seed an already populated schema.
)
echo.
pause
exit /b %RESULT%

:make_system
set "SQL=%WORK%\system.sql"
> "%SQL%" echo WHENEVER OSERROR EXIT FAILURE ROLLBACK
>>"%SQL%" echo WHENEVER SQLERROR EXIT FAILURE ROLLBACK
>>"%SQL%" echo SET ECHO OFF
>>"%SQL%" echo SET VERIFY OFF
>>"%SQL%" echo SET SERVEROUTPUT ON
>>"%SQL%" echo DECLARE
>>"%SQL%" echo   n NUMBER;
>>"%SQL%" echo BEGIN
>>"%SQL%" echo   IF SYS_CONTEXT^('USERENV','SESSION_USER'^) != 'SYSTEM' OR SYS_CONTEXT^('USERENV','CON_NAME'^) = 'CDB$ROOT' THEN
>>"%SQL%" echo     RAISE_APPLICATION_ERROR^(-20001,'Connect as SYSTEM to the target PDB.'^);
>>"%SQL%" echo   END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM nls_database_parameters WHERE parameter='NLS_CHARACTERSET' AND value='AL32UTF8';
>>"%SQL%" echo   IF n != 1 THEN RAISE_APPLICATION_ERROR^(-20002,'AL32UTF8 database character set required for original multilingual seed text.'^); END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM all_users WHERE UPPER^(username^) IN ^('MASTER','MASTERUSER'^);
>>"%SQL%" echo   IF n != 0 THEN RAISE_APPLICATION_ERROR^(-20003,'Existing master/masteruser detected. Use mode 2 or 3 if appropriate.'^); END IF;
>>"%SQL%" echo END;
>>"%SQL%" echo /
>>"%SQL%" echo @db.sql
>>"%SQL%" echo @role_dbuser.sql
>>"%SQL%" echo EXIT SUCCESS
if not exist "%SQL%" exit /b 1
exit /b 0

:make_owner
set "SQL=%WORK%\owner.sql"
> "%SQL%" echo WHENEVER OSERROR EXIT FAILURE ROLLBACK
>>"%SQL%" echo WHENEVER SQLERROR EXIT FAILURE ROLLBACK
>>"%SQL%" echo SET ECHO OFF
>>"%SQL%" echo SET VERIFY OFF
>>"%SQL%" echo SET DEFINE OFF
>>"%SQL%" echo SET SERVEROUTPUT ON
>>"%SQL%" echo DECLARE
>>"%SQL%" echo   n NUMBER;
>>"%SQL%" echo BEGIN
>>"%SQL%" echo   IF SYS_CONTEXT^('USERENV','SESSION_USER'^) != 'master' OR SYS_CONTEXT^('USERENV','CON_NAME'^) = 'CDB$ROOT' THEN
>>"%SQL%" echo     RAISE_APPLICATION_ERROR^(-20001,'Connect as lowercase master in the target PDB.'^);
>>"%SQL%" echo   END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM nls_database_parameters WHERE parameter='NLS_CHARACTERSET' AND value='AL32UTF8';
>>"%SQL%" echo   IF n != 1 THEN RAISE_APPLICATION_ERROR^(-20002,'AL32UTF8 database character set required for original multilingual seed text.'^); END IF;
if "%MODE%"=="SEED" goto owner_preflight_end
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM all_users WHERE username='masteruser';
>>"%SQL%" echo   IF n != 1 THEN RAISE_APPLICATION_ERROR^(-20003,'Create the lowercase masteruser first.'^); END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM user_objects WHERE object_type IN ^('TABLE','VIEW','SEQUENCE','INDEX','MATERIALIZED VIEW'^);
>>"%SQL%" echo   IF n != 0 THEN RAISE_APPLICATION_ERROR^(-20004,'Schema already contains objects. DDL not executed.'^); END IF;

:owner_preflight_end
>>"%SQL%" echo END;
>>"%SQL%" echo /
if "%MODE%"=="SEED" goto owner_verify
>>"%SQL%" echo SET FEEDBACK OFF
>>"%SQL%" echo PROMPT Creating masterdata tables and constraints...
>>"%SQL%" echo @ddl.sql
>>"%SQL%" echo PROMPT Applying masterdata grants...
>>"%SQL%" echo @grants.sql

:owner_verify
>>"%SQL%" echo DECLARE
>>"%SQL%" echo   n NUMBER;
>>"%SQL%" echo BEGIN
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM user_tables WHERE table_name != 'mv_syncjob_max_times';
>>"%SQL%" echo   IF n != 63 THEN RAISE_APPLICATION_ERROR^(-20005,'Expected 63 masterdata tables. Seed not executed.'^); END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM user_sequences;
>>"%SQL%" echo   IF n != 3 THEN RAISE_APPLICATION_ERROR^(-20006,'Expected 3 sequences. Seed not executed.'^); END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM user_mviews WHERE mview_name='mv_syncjob_max_times';
>>"%SQL%" echo   IF n != 1 THEN RAISE_APPLICATION_ERROR^(-20007,'Expected mv_syncjob_max_times. Seed not executed.'^); END IF;
>>"%SQL%" echo   DBMS_OUTPUT.PUT_LINE^('Table, sequence and materialized view counts verified.'^);
>>"%SQL%" echo END;
>>"%SQL%" echo /
>>"%SQL%" echo @dml.sql
>>"%SQL%" echo EXIT SUCCESS
if not exist "%SQL%" exit /b 1
exit /b 0
){throw 'Invalid connection target'}; $descriptor='MOSIPDB=(DESCRIPTION=(ADDRESS=(PROTOCOL=TCP)(HOST='+$Matches[1]+')(PORT='+$Matches[2]+'))(CONNECT_DATA=(SERVICE_NAME='+$Matches[3]+')))'; Set-Content -LiteralPath 'tnsnames.ora' -Value $descriptor -Encoding Ascii; $env:TNS_ADMIN=$env:WORK;" ^
    "$a=[char]39; Set-Content -LiteralPath 'seed_login.par' -Value ('userid='+$a+$q+'master'+$q+'@MOSIPDB'+$a) -Encoding Ascii; if($remote){foreach($f in @('tnsnames.ora','seed_login.par')){docker.exe cp $f ($env:CONTAINER+':'+$env:REMOTE+'/'+$f); if($LASTEXITCODE -ne 0){throw ('Cannot copy SQL*Loader connection file: '+$f)}}};" ^
    "function Invoke-Client($exe,$parameters){ if($remote){ $password | & docker.exe exec -i -e 'NLS_LANG=AMERICAN_AMERICA.AL32UTF8' -w $env:REMOTE $env:CONTAINER $exe @parameters } else { $password | & $exe @parameters }; if($LASTEXITCODE -ne 0){throw ($exe+' failed: '+$LASTEXITCODE)} }" ^
    "function Read-LoadLog($table){$log='seed_'+$table+'.log'; if($remote){$output=& docker.exe exec $env:CONTAINER cat ($env:REMOTE+'/'+$log); if($LASTEXITCODE -ne 0){throw 'Cannot read loader log'}; return ($output -join [Environment]::NewLine)}; return (Get-Content -LiteralPath $log -Raw -Encoding UTF8)}" ^
    "$verify=@('WHENEVER OSERROR EXIT FAILURE ROLLBACK','WHENEVER SQLERROR EXIT FAILURE ROLLBACK','SET SERVEROUTPUT ON','DECLARE n NUMBER;','BEGIN'); $total=0;" ^
    "foreach($entry in $entries){ $table=($entry -split '\|')[0]; Write-Host ('Loading master-'+$table+'.csv'); try { Invoke-Client 'sqlldr' @('parfile=seed_login.par',('control=seed_'+$table+'.ctl'),('log=seed_'+$table+'.log'),('bad=seed_'+$table+'.bad')) } catch { try { Write-Host (Read-LoadLog $table) } catch {}; throw }; $log=Read-LoadLog $table; $countMatches=[regex]::Matches($log,'(?im)^\s*(\d+)\s+Rows?\s+successfully loaded\.'); if($countMatches.Count -ne 1){throw ('Cannot verify SQL*Loader count for '+$table)}; $count=[int]$countMatches[0].Groups[1].Value; if($count -ne $expected[$table]){throw ('Source row count mismatch: '+$table+' expected '+$expected[$table]+' loaded '+$count)}; $total+=$count; $qualified=$q+'master'+$q+'.'+$q+$table+$q; $verify+=('  SELECT COUNT(*) INTO n FROM '+$qualified+';'); $verify+=('  IF n <> '+$count+' THEN RAISE_APPLICATION_ERROR(-20004,''Unexpected row count: '+$table+'''); END IF;') }" ^
    "$verify+=@('END;','/','@seed_finish.sql','EXIT FAILURE ROLLBACK'); Set-Content -LiteralPath 'seed_verify.sql' -Value $verify -Encoding Ascii; if($remote){docker.exe cp 'seed_verify.sql' ($env:CONTAINER+':'+$env:REMOTE+'/seed_verify.sql'); if($LASTEXITCODE -ne 0){throw 'Cannot copy verification script'}};" ^
    "Invoke-Client 'sqlplus' @('-L','-S',$user,'@seed_verify.sql'); Write-Host ('Verified '+$total+' CSV seed rows in '+$entries.Count+' tables.'); exit 0"
if errorlevel 1 goto cleanup
goto success

:native_failed
popd
goto cleanup

:success
set "RESULT=0"
echo.
echo SUCCESS: masterdata table and seed checks passed.
echo Expected: 63 application tables, 3 sequences, 1 materialized view.
echo Seed row counts verified against the CSV files.
goto cleanup

:cleanup
if not "%RESULT%"=="0" (
    if defined REMOTE_CREATED docker exec -w "%REMOTE%" "%CONTAINER%" sh -c "if test -f seed_controls.sql; then grep -E 'ORA-|SP2-|PLS-' seed_controls.sql || true; fi" 2>nul
    if defined LOCAL_CREATED if exist "%WORK%\seed_controls.sql" findstr /R /C:"ORA-" /C:"SP2-" /C:"PLS-" "%WORK%\seed_controls.sql"
)
if defined REMOTE_CREATED docker exec "%CONTAINER%" rm -rf "%REMOTE%" >nul 2>&1
if defined LOCAL_CREATED rmdir /S /Q "%WORK%" >nul 2>&1
popd
goto finish

:finish
if not "%RESULT%"=="0" (
    echo.
    echo Deployment stopped or cancelled. Review the messages above.
    echo No automatic database cleanup was attempted.
    echo Do not rerun DDL on a partially created schema or seed an already populated schema.
)
echo.
pause
exit /b %RESULT%

:make_system
set "SQL=%WORK%\system.sql"
> "%SQL%" echo WHENEVER OSERROR EXIT FAILURE ROLLBACK
>>"%SQL%" echo WHENEVER SQLERROR EXIT FAILURE ROLLBACK
>>"%SQL%" echo SET ECHO OFF
>>"%SQL%" echo SET VERIFY OFF
>>"%SQL%" echo SET SERVEROUTPUT ON
>>"%SQL%" echo DECLARE
>>"%SQL%" echo   n NUMBER;
>>"%SQL%" echo BEGIN
>>"%SQL%" echo   IF SYS_CONTEXT^('USERENV','SESSION_USER'^) != 'SYSTEM' OR SYS_CONTEXT^('USERENV','CON_NAME'^) = 'CDB$ROOT' THEN
>>"%SQL%" echo     RAISE_APPLICATION_ERROR^(-20001,'Connect as SYSTEM to the target PDB.'^);
>>"%SQL%" echo   END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM nls_database_parameters WHERE parameter='NLS_CHARACTERSET' AND value='AL32UTF8';
>>"%SQL%" echo   IF n != 1 THEN RAISE_APPLICATION_ERROR^(-20002,'AL32UTF8 database character set required for original multilingual seed text.'^); END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM all_users WHERE UPPER^(username^) IN ^('MASTER','MASTERUSER'^);
>>"%SQL%" echo   IF n != 0 THEN RAISE_APPLICATION_ERROR^(-20003,'Existing master/masteruser detected. Use mode 2 or 3 if appropriate.'^); END IF;
>>"%SQL%" echo END;
>>"%SQL%" echo /
>>"%SQL%" echo @db.sql
>>"%SQL%" echo @role_dbuser.sql
>>"%SQL%" echo EXIT SUCCESS
if not exist "%SQL%" exit /b 1
exit /b 0

:make_owner
set "SQL=%WORK%\owner.sql"
> "%SQL%" echo WHENEVER OSERROR EXIT FAILURE ROLLBACK
>>"%SQL%" echo WHENEVER SQLERROR EXIT FAILURE ROLLBACK
>>"%SQL%" echo SET ECHO OFF
>>"%SQL%" echo SET VERIFY OFF
>>"%SQL%" echo SET DEFINE OFF
>>"%SQL%" echo SET SERVEROUTPUT ON
>>"%SQL%" echo DECLARE
>>"%SQL%" echo   n NUMBER;
>>"%SQL%" echo BEGIN
>>"%SQL%" echo   IF SYS_CONTEXT^('USERENV','SESSION_USER'^) != 'master' OR SYS_CONTEXT^('USERENV','CON_NAME'^) = 'CDB$ROOT' THEN
>>"%SQL%" echo     RAISE_APPLICATION_ERROR^(-20001,'Connect as lowercase master in the target PDB.'^);
>>"%SQL%" echo   END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM nls_database_parameters WHERE parameter='NLS_CHARACTERSET' AND value='AL32UTF8';
>>"%SQL%" echo   IF n != 1 THEN RAISE_APPLICATION_ERROR^(-20002,'AL32UTF8 database character set required for original multilingual seed text.'^); END IF;
if "%MODE%"=="SEED" goto owner_preflight_end
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM all_users WHERE username='masteruser';
>>"%SQL%" echo   IF n != 1 THEN RAISE_APPLICATION_ERROR^(-20003,'Create the lowercase masteruser first.'^); END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM user_objects WHERE object_type IN ^('TABLE','VIEW','SEQUENCE','INDEX','MATERIALIZED VIEW'^);
>>"%SQL%" echo   IF n != 0 THEN RAISE_APPLICATION_ERROR^(-20004,'Schema already contains objects. DDL not executed.'^); END IF;

:owner_preflight_end
>>"%SQL%" echo END;
>>"%SQL%" echo /
if "%MODE%"=="SEED" goto owner_verify
>>"%SQL%" echo SET FEEDBACK OFF
>>"%SQL%" echo PROMPT Creating masterdata tables and constraints...
>>"%SQL%" echo @ddl.sql
>>"%SQL%" echo PROMPT Applying masterdata grants...
>>"%SQL%" echo @grants.sql

:owner_verify
>>"%SQL%" echo DECLARE
>>"%SQL%" echo   n NUMBER;
>>"%SQL%" echo BEGIN
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM user_tables WHERE table_name != 'mv_syncjob_max_times';
>>"%SQL%" echo   IF n != 63 THEN RAISE_APPLICATION_ERROR^(-20005,'Expected 63 masterdata tables. Seed not executed.'^); END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM user_sequences;
>>"%SQL%" echo   IF n != 3 THEN RAISE_APPLICATION_ERROR^(-20006,'Expected 3 sequences. Seed not executed.'^); END IF;
>>"%SQL%" echo   SELECT COUNT^(*^) INTO n FROM user_mviews WHERE mview_name='mv_syncjob_max_times';
>>"%SQL%" echo   IF n != 1 THEN RAISE_APPLICATION_ERROR^(-20007,'Expected mv_syncjob_max_times. Seed not executed.'^); END IF;
>>"%SQL%" echo   DBMS_OUTPUT.PUT_LINE^('Table, sequence and materialized view counts verified.'^);
>>"%SQL%" echo END;
>>"%SQL%" echo /
>>"%SQL%" echo @dml.sql
>>"%SQL%" echo EXIT SUCCESS
if not exist "%SQL%" exit /b 1
exit /b 0
