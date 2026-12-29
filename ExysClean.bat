@echo off
setlocal DisableDelayedExpansion
set "MODO_COMPLETO="
set "CODIGO_SAIDA=0"
set "CP_ORIGINAL="

rem Captura o ultimo campo do CHCP para restaurar a pagina original ao sair.
for /f "tokens=*" %%a in ('chcp') do for %%b in (%%a) do set "CP_ORIGINAL=%%b"
if defined CP_ORIGINAL chcp 65001 >nul
title ExysClean 3.2 - Manutenção do Windows

fltmc >nul 2>&1
if errorlevel 1 goto sem_admin
goto menu

:sem_admin
echo [FALHA] O ExysClean precisa de permissao de administrador.
echo Clique com o botão direito no arquivo e escolha "Executar como administrador".
pause
set "CODIGO_SAIDA=1"
goto finalizar

:menu
cls
echo ============================================================
echo                    ExysClean
echo ============================================================
echo.
echo [1] Limpeza do sistema       - cache DNS, Lixeira, Windows Update e temporários
echo [2] Reparar o Windows        - DISM, SFC e limpeza opcional de componentes
echo [3] Otimização de disco      - SysMain restaurável e CHKDSK
echo [4] Otimização avançada      - energia e política do Copilot restauráveis
echo [5] Redefinir a rede         - TCP/IP e Winsock
echo [6] Modo completo            - opções 1 a 4 e reinício em 60 segundos
echo [7] Restaurar configurações  - reverte alterações registradas pelo ExysClean
echo [8] Sair
echo.
choice /c 12345678 /n /m "Escolha uma opção (1-8): "

if errorlevel 8 goto finalizar
if errorlevel 7 goto restaurar_configuracoes
if errorlevel 6 goto completo
if errorlevel 5 goto call_rede
if errorlevel 4 goto call_avancada
if errorlevel 3 goto call_disco
if errorlevel 2 goto call_reparar
if errorlevel 1 goto call_limpeza
goto menu

:call_limpeza
echo.
echo [AVISO] A limpeza esvazia a Lixeira da conta atual e remove arquivos temporarios e cache de atualizacoes.
choice /c SN /n /m "Deseja continuar com a limpeza? (S/N): "
if errorlevel 2 (
    echo [CANCELADO] Limpeza cancelada; nenhuma etapa foi executada.
    goto menu
)
call :limpeza_rapida
pause
goto menu

:call_reparar
call :manutencao_profunda
pause
goto menu

:call_disco
call :disco
pause
goto menu

:call_avancada
call :avancada
pause
goto menu

:call_rede
call :rede
pause
goto menu

rem A limpeza acumula falhas para evitar agendar o reinicio no modo completo.
:limpeza_rapida
set "FALHA_LIMPEZA=0"
set "TEMP_PATH="
set "TEMP_PATH_SHORT="
set "TEMP_LOCALAPPDATA_PATH="
set "TEMP_LOCALAPPDATA_SHORT="
set "TEMP_WINDOWS_PATH="
set "TEMP_WINDOWS_SHORT="
set "TEMP_VALIDADO="
set "TEMP_VALIDADO_SHORT="
set "CAMINHO_LIMPEZA="
echo.
echo [1/4] Limpando o cache DNS...
ipconfig /flushdns >nul 2>&1
if errorlevel 1 (
    echo [FALHA] Não foi possível limpar o cache DNS.
    set "FALHA_LIMPEZA=1"
    call :registrar_resultado 2
) else (
    echo [OK] Cache DNS limpo.
)

echo.
echo [2/4] Esvaziando a Lixeira...
call :executar_helper -Action ClearRecycleBin
set "RESULTADO_HELPER=%errorlevel%"
call :registrar_resultado %RESULTADO_HELPER%
if not "%RESULTADO_HELPER%"=="0" set "FALHA_LIMPEZA=1"

echo.
echo [3/4] Limpando o cache de download do Windows Update...
call :executar_helper -Action ClearUpdateCache
set "RESULTADO_HELPER=%errorlevel%"
call :registrar_resultado %RESULTADO_HELPER%
if not "%RESULTADO_HELPER%"=="0" set "FALHA_LIMPEZA=1"

echo.
echo [4/4] Limpando arquivos temporários...
call :limpar_temp_usuario
call :limpar_temp_windows
if "%FALHA_LIMPEZA%"=="0" (
    echo [OK] Limpeza concluída e verificada.
) else (
    echo [PARCIAL] A limpeza terminou com etapas incompletas; consulte as mensagens acima.
)
goto :eof

rem Normaliza TEMP e so aceita os caminhos temporarios padrao conhecidos.
:limpar_temp_usuario
set "TEMP_PATH="
set "TEMP_PATH_SHORT="
set "TEMP_LOCALAPPDATA_PATH="
set "TEMP_LOCALAPPDATA_SHORT="
set "TEMP_WINDOWS_PATH="
set "TEMP_WINDOWS_SHORT="
set "TEMP_VALIDADO="
set "TEMP_VALIDADO_SHORT="
if not defined TEMP goto temp_nao_definida
pushd "%TEMP%" >nul 2>&1
if errorlevel 1 goto temp_resolver_erro
set "TEMP_PATH=%CD%"
for %%I in (.) do set "TEMP_PATH_SHORT=%%~sI"
popd
if defined LOCALAPPDATA goto temp_resolver_perfil
goto temp_resolver_windows

:temp_resolver_perfil
pushd "%LOCALAPPDATA%\Temp" >nul 2>&1
if errorlevel 1 goto temp_resolver_windows
set "TEMP_LOCALAPPDATA_PATH=%CD%"
for %%I in (.) do set "TEMP_LOCALAPPDATA_SHORT=%%~sI"
popd

:temp_resolver_windows
if not defined WINDIR goto temp_comparar
pushd "%WINDIR%\Temp" >nul 2>&1
if errorlevel 1 goto temp_comparar
set "TEMP_WINDOWS_PATH=%CD%"
for %%I in (.) do set "TEMP_WINDOWS_SHORT=%%~sI"
popd

:temp_comparar
if /i "%TEMP_PATH%"=="%TEMP_LOCALAPPDATA_PATH%" goto temp_verificar
if defined TEMP_LOCALAPPDATA_SHORT if /i "%TEMP_PATH_SHORT%"=="%TEMP_LOCALAPPDATA_SHORT%" goto temp_verificar
if /i "%TEMP_PATH%"=="%TEMP_WINDOWS_PATH%" goto temp_verificar
if defined TEMP_WINDOWS_SHORT if /i "%TEMP_PATH_SHORT%"=="%TEMP_WINDOWS_SHORT%" goto temp_verificar
goto temp_invalido

:temp_verificar
if not exist "%TEMP_PATH%\." goto temp_inexistente
set "TEMP_VALIDADO=%TEMP_PATH%"
set "TEMP_VALIDADO_SHORT=%TEMP_PATH_SHORT%"
set "CAMINHO_LIMPEZA=%TEMP_VALIDADO%"
call :limpar_diretorio
goto :eof

:temp_nao_definida
echo [IGNORADO] A variavel TEMP nao esta definida; nenhum caminho alternativo sera apagado.
set "FALHA_LIMPEZA=1"
call :registrar_resultado 3
goto :eof

:temp_invalido
echo [IGNORADO] TEMP nao corresponde a uma pasta temporaria padrao; o caminho foi ignorado por seguranca.
set "FALHA_LIMPEZA=1"
call :registrar_resultado 3
goto :eof

:temp_resolver_erro
if exist "%TEMP%\." goto temp_inacessivel
:temp_inexistente
echo [IGNORADO] A pasta temporaria padrao nao foi encontrada.
set "FALHA_LIMPEZA=1"
call :registrar_resultado 3
goto :eof

:temp_inacessivel
echo [FALHA] A pasta temporaria padrao existe, mas nao pode ser acessada.
set "FALHA_LIMPEZA=1"
call :registrar_resultado 2
goto :eof

:limpar_temp_windows
set "TEMP_WINDOWS_PATH="
set "TEMP_WINDOWS_SHORT="
if not defined WINDIR (
    echo [IGNORADO] WINDIR nao esta definido; o TEMP do Windows nao foi limpo.
    set "FALHA_LIMPEZA=1"
    call :registrar_resultado 3
    goto :eof
)
pushd "%WINDIR%\Temp" >nul 2>&1
if errorlevel 1 goto temp_windows_pushd_erro
set "TEMP_WINDOWS_PATH=%CD%"
for %%I in (.) do set "TEMP_WINDOWS_SHORT=%%~sI"
popd
if /i "%TEMP_VALIDADO%"=="%TEMP_WINDOWS_PATH%" (
    echo [IGNORADO] "%WINDIR%\Temp" ja foi tratada como pasta TEMP.
    goto :eof
)
if defined TEMP_VALIDADO_SHORT if /i "%TEMP_VALIDADO_SHORT%"=="%TEMP_WINDOWS_SHORT%" (
    echo [IGNORADO] "%WINDIR%\Temp" ja foi tratada como pasta TEMP.
    goto :eof
)
if not exist "%TEMP_WINDOWS_PATH%\." goto :eof
set "CAMINHO_LIMPEZA=%TEMP_WINDOWS_PATH%"
call :limpar_diretorio
goto :eof

:temp_windows_pushd_erro
if exist "%WINDIR%\Temp\." (
    echo [FALHA] A pasta temporaria do Windows existe, mas nao pode ser acessada.
    set "FALHA_LIMPEZA=1"
    call :registrar_resultado 2
) else (
    echo [IGNORADO] A pasta temporaria do Windows nao existe.
    set "FALHA_LIMPEZA=1"
    call :registrar_resultado 3
)
goto :eof

rem Limpa somente o conteudo do diretorio validado e verifica itens residuais.
:limpar_diretorio
if not defined CAMINHO_LIMPEZA goto limpar_diretorio_fim
if "%CAMINHO_LIMPEZA%"=="" goto limpar_diretorio_fim
pushd "%CAMINHO_LIMPEZA%" >nul 2>&1
if errorlevel 1 goto limpar_diretorio_pushd_erro
del /q /s "*.*" >nul 2>&1
if errorlevel 1 (
    echo [PARCIAL] Alguns arquivos nao puderam ser removidos de "%CAMINHO_LIMPEZA%".
    set "FALHA_LIMPEZA=1"
    call :registrar_resultado 3
)
set "RESIDUO_LIMPEZA="
for /d %%x in (*) do if exist "%%x\." (
    rd /s /q "%%x" >nul 2>&1
    if errorlevel 1 (
        echo [PARCIAL] Uma ou mais pastas nao puderam ser removidas de "%CAMINHO_LIMPEZA%".
        set "FALHA_LIMPEZA=1"
        call :registrar_resultado 3
    )
)
for %%F in (*) do if exist "%%F" set "RESIDUO_LIMPEZA=1"
for /d %%D in (*) do if exist "%%D\." set "RESIDUO_LIMPEZA=1"
if defined RESIDUO_LIMPEZA (
    echo [PARCIAL] Ainda ha arquivos, pastas ou erros de acesso em "%CAMINHO_LIMPEZA%".
    set "FALHA_LIMPEZA=1"
    call :registrar_resultado 3
)
popd
goto limpar_diretorio_fim

:limpar_diretorio_acesso
echo [FALHA] Nao foi possivel acessar "%CAMINHO_LIMPEZA%" para limpeza.
set "FALHA_LIMPEZA=1"
call :registrar_resultado 2
goto limpar_diretorio_fim

:limpar_diretorio_pushd_erro
if exist "%CAMINHO_LIMPEZA%\." goto limpar_diretorio_acesso
goto limpar_diretorio_ausente

:limpar_diretorio_ausente
echo [IGNORADO] O diretorio "%CAMINHO_LIMPEZA%" nao existe.
set "FALHA_LIMPEZA=1"
call :registrar_resultado 3
:limpar_diretorio_fim
set "CAMINHO_LIMPEZA="
goto :eof

:restaurar_configuracoes
echo.
echo [AVISO] O ExysClean tentara restaurar somente configuracoes registradas e sem alteracoes independentes.
call :executar_helper -Action Describe
set "RESULTADO_HELPER=%errorlevel%"
if "%RESULTADO_HELPER%"=="2" (
    pause
    goto menu
)
if not "%RESULTADO_HELPER%"=="0" (
    call :registrar_resultado %RESULTADO_HELPER%
    pause
    goto menu
)
choice /c SN /n /m "Deseja restaurar as configuracoes listadas? (S/N): "
if errorlevel 2 (
    echo [CANCELADO] Restauracao cancelada; nenhuma alteracao foi solicitada.
    goto menu
)
if errorlevel 1 (
    call :executar_helper -Action Restore
    set "RESULTADO_HELPER=%errorlevel%"
    if not "%RESULTADO_HELPER%"=="2" call :registrar_resultado %RESULTADO_HELPER%
)
pause
goto menu

:executar_helper
set "POWERSHELL_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%POWERSHELL_EXE%" (
    echo [FALHA] Windows PowerShell nao foi encontrado; nenhuma operacao auxiliar foi executada.
    exit /b 2
)
"%POWERSHELL_EXE%" -NoLogo -NoProfile -File "%~dp0ExysClean.Settings.ps1" %*
set "RESULTADO_HELPER=%errorlevel%"
if "%RESULTADO_HELPER%"=="0" exit /b 0
if "%RESULTADO_HELPER%"=="2" exit /b 2
if "%RESULTADO_HELPER%"=="3" exit /b 3
if "%RESULTADO_HELPER%"=="4" exit /b 4
echo [FALHA] PowerShell nao concluiu o auxiliar (codigo %RESULTADO_HELPER%). Verifique mensagens de bloqueio ou erro acima.
exit /b 2

:registrar_resultado
if "%~1"=="4" (
    set "CODIGO_SAIDA=4"
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
    goto :eof
)
if "%~1"=="3" (
    if not "%CODIGO_SAIDA%"=="4" set "CODIGO_SAIDA=3"
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
    goto :eof
)
if "%~1"=="2" (
    if not "%CODIGO_SAIDA%"=="4" if not "%CODIGO_SAIDA%"=="3" set "CODIGO_SAIDA=2"
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
)
goto :eof

rem O DISM/SFC usam a pagina original do terminal; 3010 indica sucesso com reinicio pendente.
:manutencao_profunda
set "FALHA_MANUTENCAO=0"
set "PENDENTE_MANUTENCAO=0"
echo.
echo [1/2] Reparando a imagem do Windows com DISM...
echo DISM (Deployment Image Servicing and Management) repara a imagem do Windows.
if defined CP_ORIGINAL chcp %CP_ORIGINAL% >nul
dism /online /cleanup-image /restorehealth
set "RESULTADO_COMANDO=%errorlevel%"
if "%RESULTADO_COMANDO%"=="0" (
    echo [OK] DISM /RestoreHealth concluido.
) else if "%RESULTADO_COMANDO%"=="3010" (
    echo [PENDENTE] DISM /RestoreHealth concluiu; e necessaria uma reinicializacao.
    set "PENDENTE_MANUTENCAO=1"
    call :registrar_resultado 3
) else (
    echo [FALHA] DISM /RestoreHealth retornou codigo %RESULTADO_COMANDO%.
    set "FALHA_MANUTENCAO=1"
    call :registrar_resultado 2
)

echo.
echo [2/2] Verificando arquivos do sistema com SFC...
echo SFC (System File Checker) verifica e repara arquivos protegidos do Windows.
sfc /scannow
set "RESULTADO_COMANDO=%errorlevel%"
if "%RESULTADO_COMANDO%"=="0" (
    echo [OK] SFC /scannow concluiu.
) else (
    if "%RESULTADO_COMANDO%"=="3010" (
        echo [PENDENTE] SFC /scannow concluiu; e necessaria uma reinicializacao.
        set "PENDENTE_MANUTENCAO=1"
        call :registrar_resultado 3
    ) else (
        echo [FALHA] SFC /scannow retornou codigo %RESULTADO_COMANDO%.
        set "FALHA_MANUTENCAO=1"
        call :registrar_resultado 2
    )
)
if defined CP_ORIGINAL chcp 65001 >nul

echo.
echo A limpeza de componentes remove versoes substituidas; ela nao e pre-requisito da reparacao.
choice /c SN /n /t 10 /d N /m "Deseja executar DISM /StartComponentCleanup separadamente? (S/N, padrao N): "
if errorlevel 2 goto limpeza_componentes_ignorada
if errorlevel 1 goto limpeza_componentes
goto limpeza_componentes_ignorada

:limpeza_componentes
if defined CP_ORIGINAL chcp %CP_ORIGINAL% >nul
dism /online /cleanup-image /startcomponentcleanup
set "RESULTADO_COMANDO=%errorlevel%"
if "%RESULTADO_COMANDO%"=="0" (
    echo [OK] DISM /StartComponentCleanup concluiu.
) else if "%RESULTADO_COMANDO%"=="3010" (
    echo [PENDENTE] DISM /StartComponentCleanup concluiu; e necessaria uma reinicializacao.
    set "PENDENTE_MANUTENCAO=1"
    call :registrar_resultado 3
) else (
    echo [FALHA] DISM /StartComponentCleanup retornou codigo %RESULTADO_COMANDO%.
    set "FALHA_MANUTENCAO=1"
    call :registrar_resultado 2
)
if defined CP_ORIGINAL chcp 65001 >nul
goto verificar_pendente_manutencao

:limpeza_componentes_ignorada
echo [IGNORADO] A limpeza de componentes nao foi executada.

:verificar_pendente_manutencao
reg query "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending" >nul 2>&1
if not errorlevel 1 set "PENDENTE_MANUTENCAO=1"
reg query "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired" >nul 2>&1
if not errorlevel 1 set "PENDENTE_MANUTENCAO=1"
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager" /v PendingFileRenameOperations >nul 2>&1
if not errorlevel 1 set "PENDENTE_MANUTENCAO=1"
if "%PENDENTE_MANUTENCAO%"=="1" (
    echo [PENDENTE] O Windows indica que uma reinicializacao e necessaria para concluir manutencao.
    call :registrar_resultado 3
)
if "%PENDENTE_MANUTENCAO%"=="1" (
    echo [AVISO] A manutencao esta pendente de reinicializacao ou exige atencao adicional.
) else if "%FALHA_MANUTENCAO%"=="0" (
    echo [OK] Todas as etapas executadas concluiram sem falhas reportadas.
) else (
    echo [PARCIAL] A manutencao terminou com uma ou mais falhas; consulte cada resultado.
)
goto :eof

:disco
set "AVISO_CHKDSK="
echo.
echo [1/2] Configuração do SysMain
if "%MODO_COMPLETO%"=="1" (
    echo [IGNORADO] No modo completo, o SysMain não será alterado.
    goto confirmar_chkdsk
)
echo Desativar o SysMain pode afetar o carregamento de aplicativos.
choice /c SN /n /t 10 /d N /m "Deseja desativar o SysMain? (S/N, padrão N): "
if errorlevel 2 goto manter_sysmain
if errorlevel 1 goto desativar_sysmain
goto manter_sysmain

:desativar_sysmain
echo [AVISO] O estado original do SysMain sera salvo antes de qualquer alteracao.
call :executar_helper -Action Apply -SysMain
set "RESULTADO_HELPER=%errorlevel%"
call :registrar_resultado %RESULTADO_HELPER%
goto confirmar_chkdsk

:manter_sysmain
echo [IGNORADO] SysMain mantido sem alteracoes.

:confirmar_chkdsk
echo.
echo [2/2] CHKDSK pode agendar uma verificação do disco na próxima inicialização.
choice /c SN /n /t 10 /d N /m "Deseja executar CHKDSK /f em %SystemDrive%? (S/N, padrão N): "
if errorlevel 2 goto chkdsk_cancelado
if errorlevel 1 goto executar_chkdsk
goto chkdsk_cancelado

:executar_chkdsk
echo CHKDSK verifica o sistema de arquivos e pode solicitar confirmacao no idioma do Windows.
chkdsk "%SystemDrive%" /f
set "RESULTADO_COMANDO=%errorlevel%"
if "%RESULTADO_COMANDO%"=="0" echo [OK] CHKDSK nao encontrou erros.
if "%RESULTADO_COMANDO%"=="1" (
    echo [AVISO] CHKDSK encontrou e corrigiu erros.
    set "AVISO_CHKDSK=1"
)
if "%RESULTADO_COMANDO%"=="2" (
    echo [AVISO] CHKDSK executou ou nao executou a limpeza; o resultado requer atencao.
    call :registrar_resultado 3
)
if "%RESULTADO_COMANDO%"=="3" (
    echo [FALHA] CHKDSK nao conseguiu verificar ou corrigir a unidade.
    call :registrar_resultado 2
)
if %RESULTADO_COMANDO% GTR 3 (
    echo [FALHA] CHKDSK retornou codigo nao documentado %RESULTADO_COMANDO%.
    call :registrar_resultado 2
)
goto :eof

:chkdsk_cancelado
echo [CANCELADO] CHKDSK cancelado; nenhum comando foi executado.
goto :eof

:avancada
set "APLICAR_PLANO="
set "APLICAR_COPILOT="
echo.
echo [1/2] Plano de energia
if "%MODO_COMPLETO%"=="1" (
    echo [IGNORADO] No modo completo, o plano de energia nao sera alterado.
    goto confirmar_copilot
)
echo AVISO: Desempenho Maximo pode reduzir a bateria e aumentar o aquecimento.
choice /c SN /n /t 10 /d N /m "Deseja aplicar esse plano? (S/N, padrao N): "
if errorlevel 2 goto energia_ignorada
if errorlevel 1 goto configurar_energia
goto energia_ignorada

:configurar_energia
set "APLICAR_PLANO=1"
goto confirmar_copilot

:energia_ignorada
echo [IGNORADO] Plano de energia mantido sem alteracoes.

:confirmar_copilot
echo.
echo [2/2] Política do Windows Copilot
echo A alteracao grava uma politica para o usuario atual e para o computador.
choice /c SN /n /t 10 /d N /m "Deseja aplicar a politica para desativar o Windows Copilot? (S/N, padrao N): "
if errorlevel 2 goto copilot_ignorado
if errorlevel 1 goto configurar_copilot
goto copilot_ignorado

:configurar_copilot
set "APLICAR_COPILOT=1"
goto aplicar_avancada

:copilot_ignorado
echo [IGNORADO] Politica do Windows Copilot mantida sem alteracoes.
goto aplicar_avancada

:aplicar_avancada
if not defined APLICAR_PLANO if not defined APLICAR_COPILOT goto :eof
echo [AVISO] O estado original sera salvo antes de qualquer alteracao.
if defined APLICAR_PLANO if defined APLICAR_COPILOT goto aplicar_plano_e_copilot
if defined APLICAR_PLANO goto aplicar_so_plano
call :executar_helper -Action Apply -Copilot
goto avancada_resultado

:aplicar_plano_e_copilot
call :executar_helper -Action Apply -PowerPlan -Copilot
goto avancada_resultado

:aplicar_so_plano
call :executar_helper -Action Apply -PowerPlan

:avancada_resultado
set "RESULTADO_HELPER=%errorlevel%"
call :registrar_resultado %RESULTADO_HELPER%
goto :eof

:rede
echo.
echo [AVISO] A redefinição pode interromper conexões e afetar VPNs e configurações de IP personalizadas.
echo Uma reinicialização pode ser necessária para concluir as alterações.
choice /c SN /n /t 10 /d N /m "Deseja continuar? (S/N, padrão N): "
if errorlevel 2 goto rede_cancelada
if errorlevel 1 goto redefinir_rede
goto rede_cancelada

:redefinir_rede
echo.
set "FALHAS_REDE=0"
echo [1/3] Liberando o endereço IP...
ipconfig /release >nul 2>&1
if errorlevel 1 (
    echo [FALHA] Nao foi possivel liberar o endereco IP.
    set "FALHAS_REDE=1"
    call :registrar_resultado 2
) else (
    echo [OK] Endereco IP liberado.
)
echo [2/3] Redefinindo Winsock...
netsh winsock reset
if errorlevel 1 (
    echo [FALHA] A redefinicao do Winsock falhou.
    set "FALHAS_REDE=1"
    call :registrar_resultado 2
) else (
    echo [OK] Redefinicao do Winsock concluida.
)
echo [3/3] Redefinindo TCP/IP...
netsh int ip reset
if errorlevel 1 (
    echo [FALHA] A redefinicao de TCP/IP falhou.
    set "FALHAS_REDE=1"
    call :registrar_resultado 2
) else (
    echo [OK] Redefinicao de TCP/IP concluida.
)
if "%FALHAS_REDE%"=="0" (
    echo [OK] As tres etapas de rede concluiram sem falhas reportadas.
) else (
    echo [PARCIAL] A redefinicao de rede terminou com falhas; confira cada resultado acima.
)
echo [INFO] Reinicie o computador se o Windows solicitar.
goto :eof

:rede_cancelada
echo [CANCELADO] Redefinicao de rede cancelada.
goto :eof

rem O modo completo so agenda reinicio se as etapas nao reportarem falhas.
:completo
set "MODO_COMPLETO=1"
set "FALHA_MODO=0"
cls
echo [AVISO] O modo completo inclui limpeza da Lixeira e arquivos temporarios, reparacao e manutencao.
choice /c SN /n /m "Deseja iniciar o modo completo? (S/N): "
if errorlevel 2 (
    echo [CANCELADO] Modo completo cancelado; nenhuma etapa foi executada.
    set "MODO_COMPLETO="
    goto menu
)
echo [OK] Iniciando as etapas do modo completo.
call :limpeza_rapida
call :manutencao_profunda
call :disco
call :avancada

if not "%FALHA_MODO%"=="0" (
    echo.
    echo [AVISO] Houve falha em uma ou mais etapas. O reinício automático não será agendado.
    set "MODO_COMPLETO="
    pause
    goto menu
)

echo.
if defined AVISO_CHKDSK (
    echo [AVISO] Etapas concluidas sem falhas impeditivas; CHKDSK corrigiu erros. Revise as mensagens acima.
) else (
    echo [OK] Etapas do modo completo terminaram sem falhas reportadas.
)
echo Aplicativos podem impedir o reinício se houver trabalho não salvo.
set "CONTAGEM_REINICIO=60"
goto contar_reinicio

:cancelar_reinicio
echo [CANCELADO] Reinicio cancelado; nenhuma solicitacao foi enviada ao Windows.
set "MODO_COMPLETO="
pause
goto menu

:contar_reinicio
choice /c CN /n /t 1 /d N /m "Reinício em %CONTAGEM_REINICIO%s. [C]ancelar: "
set "RESPOSTA_REINICIO=%errorlevel%"
if "%RESPOSTA_REINICIO%"=="2" goto diminuir_contagem
goto cancelar_reinicio

:diminuir_contagem
set /a CONTAGEM_REINICIO-=1
if not "%CONTAGEM_REINICIO%"=="0" goto contar_reinicio
echo.
echo [INFO] Enviando solicitação de reinício sem forçar o fechamento de aplicativos...
shutdown /r /t 0
if errorlevel 1 (
    echo [FALHA] O Windows recusou a solicitacao de reinicio.
    call :registrar_resultado 2
    set "MODO_COMPLETO="
    pause
    goto menu
)
echo [PENDENTE] Solicitação enviada. Aplicativos podem adiá-la para proteger arquivos não salvos.
set "MODO_COMPLETO="
goto finalizar

:finalizar
if defined CP_ORIGINAL chcp %CP_ORIGINAL% >nul 2>&1
endlocal & exit /b %CODIGO_SAIDA%
