@echo off
setlocal DisableDelayedExpansion
set "MODO_COMPLETO="
set "CODIGO_SAIDA=0"
set "CP_ORIGINAL="

rem Captura o ultimo campo do CHCP para restaurar a pagina original ao sair.
for /f "tokens=*" %%a in ('chcp') do for %%b in (%%a) do set "CP_ORIGINAL=%%b"
if defined CP_ORIGINAL chcp 65001 >nul
title ExysClean - Manutenção do Windows

fltmc >nul 2>&1
if errorlevel 1 goto sem_admin
goto menu

:sem_admin
echo [ERRO] O ExysClean precisa de permissão de administrador.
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
echo [1] Limpeza do sistema       - cache DNS, Lixeira e arquivos temporários
echo [2] Reparar o Windows        - limpeza de componentes, DISM e SFC
echo [3] Otimização de disco      - SysMain e CHKDSK
echo [4] Otimização avançada      - plano de energia e política do Copilot
echo [5] Redefinir a rede         - TCP/IP e Winsock
echo [6] Modo completo            - opções 1 a 4 e reinício em 60 segundos
echo [7] Sair
echo.
choice /c 1234567 /n /m "Escolha uma opção (1-7): "

if errorlevel 7 goto finalizar
if errorlevel 6 goto completo
if errorlevel 5 goto call_rede
if errorlevel 4 goto call_avancada
if errorlevel 3 goto call_disco
if errorlevel 2 goto call_reparar
if errorlevel 1 goto call_limpeza
goto menu

:call_limpeza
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
set "FALHA_CACHE=0"
set "ETAPA_CACHE=1"
set "TEMP_PATH="
set "TEMP_PATH_SHORT="
set "TEMP_LOCALAPPDATA_PATH="
set "TEMP_LOCALAPPDATA_SHORT="
set "TEMP_WINDOWS_PATH="
set "TEMP_WINDOWS_SHORT="
set "TEMP_VALIDADO="
set "TEMP_VALIDADO_SHORT="
set "CAMINHO_LIMPEZA="
set "WUA_ANTES=0"
set "BITS_ANTES=0"
set "DOSVC_ANTES=0"
echo.
echo [1/4] Limpando o cache DNS...
ipconfig /flushdns >nul 2>&1
if errorlevel 1 (
    echo [ERRO] Não foi possível limpar o cache DNS.
    set "FALHA_LIMPEZA=1"
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
) else (
    echo [OK] Cache DNS limpo.
)

echo.
echo [2/4] Esvaziando a Lixeira...
if defined SystemDrive if exist "%SystemDrive%\$Recycle.bin\." (
    rd /s /q "%SystemDrive%\$Recycle.bin" >nul 2>&1
    if errorlevel 1 (
        echo [AVISO] Não foi possível esvaziar completamente a Lixeira.
        set "FALHA_LIMPEZA=1"
        if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
    ) else (
        echo [OK] Operação da Lixeira concluída.
    )
) else (
    echo [INFO] A pasta da Lixeira não foi encontrada nesta unidade.
)

echo.
echo [3/4] Limpando o cache de download do Windows Update...
call :parar_servico wuauserv WUA_ANTES
call :parar_servico bits BITS_ANTES
call :parar_servico dosvc DOSVC_ANTES
if defined WINDIR set "CAMINHO_LIMPEZA=%WINDIR%\SoftwareDistribution\Download"
if defined WINDIR call :limpar_diretorio
call :iniciar_servico wuauserv %WUA_ANTES%
call :iniciar_servico bits %BITS_ANTES%
call :iniciar_servico dosvc %DOSVC_ANTES%
set "ETAPA_CACHE="
if "%FALHA_CACHE%"=="0" (
    echo [OK] Operação do cache do Windows Update concluída.
) else (
    echo [AVISO] A limpeza do Windows Update ou a restauração de um serviço encontrou falhas.
)

echo.
echo [4/4] Limpando arquivos temporários...
call :limpar_temp_usuario
call :limpar_temp_windows
if "%FALHA_LIMPEZA%"=="0" (
    echo [OK] Limpeza concluída sem falhas reportadas.
) else (
    echo [AVISO] A limpeza terminou com falhas. Consulte as mensagens acima.
)
goto :eof

rem Recebe o estado 1 somente quando o servico estava ativo e parou com sucesso.
:parar_servico
set "%~2=0"
sc query "%~1" | findstr /r /c:": *4 " >nul
if errorlevel 1 goto :eof
net stop "%~1" /y >nul 2>&1
if errorlevel 1 (
    echo [AVISO] Não foi possível parar o serviço %~1.
    set "FALHA_CACHE=1"
    set "FALHA_LIMPEZA=1"
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
    goto :eof
)
set "%~2=1"
goto :eof

rem O segundo argumento e o valor capturado, nao o nome de uma variavel.
:iniciar_servico
if not "%~2"=="1" goto :eof
net start "%~1" >nul 2>&1
if errorlevel 1 (
    echo [AVISO] Não foi possível restaurar o serviço %~1 ao estado ativo.
    set "FALHA_CACHE=1"
    set "FALHA_LIMPEZA=1"
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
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
if errorlevel 1 goto temp_inexistente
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
echo [AVISO] A variavel TEMP nao esta definida; a pasta foi ignorada.
set "FALHA_LIMPEZA=1"
if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
goto :eof

:temp_invalido
echo [AVISO] TEMP nao corresponde a uma pasta temporaria padrao; o caminho foi ignorado por seguranca.
set "FALHA_LIMPEZA=1"
if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
goto :eof

:temp_inexistente
echo [AVISO] A pasta temporaria padrao nao foi encontrada; o caminho foi ignorado.
set "FALHA_LIMPEZA=1"
if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
goto :eof

:limpar_temp_windows
set "TEMP_WINDOWS_PATH="
set "TEMP_WINDOWS_SHORT="
if not defined WINDIR goto :eof
pushd "%WINDIR%\Temp" >nul 2>&1
if errorlevel 1 goto :eof
set "TEMP_WINDOWS_PATH=%CD%"
for %%I in (.) do set "TEMP_WINDOWS_SHORT=%%~sI"
popd
if /i "%TEMP_VALIDADO%"=="%TEMP_WINDOWS_PATH%" goto :eof
if defined TEMP_VALIDADO_SHORT if /i "%TEMP_VALIDADO_SHORT%"=="%TEMP_WINDOWS_SHORT%" goto :eof
if not exist "%TEMP_WINDOWS_PATH%\." goto :eof
set "CAMINHO_LIMPEZA=%TEMP_WINDOWS_PATH%"
call :limpar_diretorio
goto :eof

rem Ignora caminhos vazios ou inexistentes antes de apagar seu conteudo.
:limpar_diretorio
if not defined CAMINHO_LIMPEZA goto limpar_diretorio_fim
if "%CAMINHO_LIMPEZA%"=="" goto limpar_diretorio_fim
if not exist "%CAMINHO_LIMPEZA%\." goto limpar_diretorio_fim
pushd "%CAMINHO_LIMPEZA%" >nul 2>&1
if errorlevel 1 goto limpar_diretorio_acesso
del /q /f /s "*.*" >nul 2>&1
if errorlevel 1 (
    echo [AVISO] Alguns arquivos nao puderam ser removidos de "%CAMINHO_LIMPEZA%".
    if "%ETAPA_CACHE%"=="1" set "FALHA_CACHE=1"
    set "FALHA_LIMPEZA=1"
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
)
for /d %%x in (*) do if exist "%%x\." (
    rd /s /q "%%x" >nul 2>&1
    if errorlevel 1 (
        echo [AVISO] Uma ou mais pastas nao puderam ser removidas de "%CAMINHO_LIMPEZA%".
        if "%ETAPA_CACHE%"=="1" set "FALHA_CACHE=1"
        set "FALHA_LIMPEZA=1"
        if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
    )
)
popd
goto limpar_diretorio_fim

:limpar_diretorio_acesso
echo [AVISO] Não foi possível acessar "%CAMINHO_LIMPEZA%" para limpeza.
if "%ETAPA_CACHE%"=="1" set "FALHA_CACHE=1"
set "FALHA_LIMPEZA=1"
if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
:limpar_diretorio_fim
set "CAMINHO_LIMPEZA="
goto :eof

rem O DISM/SFC usam a pagina original do terminal; 3010 indica sucesso com reinicio pendente.
:manutencao_profunda
set "FALHA_MANUTENCAO=0"
echo.
echo [1/3] Limpando componentes antigos do Windows...
echo Essa operação pode demorar. Aguarde a ferramenta terminar.
if defined CP_ORIGINAL chcp %CP_ORIGINAL% >nul
dism /online /cleanup-image /startcomponentcleanup
set "RESULTADO_COMANDO=%errorlevel%"
if "%RESULTADO_COMANDO%"=="0" (
    echo [OK] Limpeza de componentes concluída.
) else if "%RESULTADO_COMANDO%"=="3010" (
    echo [OK] Limpeza de componentes concluída; uma reinicialização é necessária.
) else (
    echo [ERRO] A limpeza de componentes falhou. Código: %RESULTADO_COMANDO%.
    set "FALHA_MANUTENCAO=1"
)

echo.
echo [2/3] Reparando a imagem do Windows com DISM...
dism /online /cleanup-image /restorehealth
set "RESULTADO_COMANDO=%errorlevel%"
if "%RESULTADO_COMANDO%"=="0" (
    echo [OK] DISM concluiu a restauração da imagem.
) else if "%RESULTADO_COMANDO%"=="3010" (
    echo [OK] DISM concluiu a restauração; uma reinicialização é necessária.
) else (
    echo [ERRO] A restauração da imagem pelo DISM falhou. Código: %RESULTADO_COMANDO%.
    set "FALHA_MANUTENCAO=1"
)

echo.
echo [3/3] Verificando arquivos do sistema com SFC...
sfc /scannow
set "RESULTADO_COMANDO=%errorlevel%"
if "%RESULTADO_COMANDO%"=="0" (
    echo [OK] SFC concluiu a verificação.
) else (
    echo [ERRO] A verificação do SFC retornou falha. Código: %RESULTADO_COMANDO%.
    set "FALHA_MANUTENCAO=1"
)
if defined CP_ORIGINAL chcp 65001 >nul

if "%FALHA_MANUTENCAO%"=="0" (
    echo [OK] Etapas de manutenção concluídas sem falhas reportadas.
) else (
    echo [AVISO] A manutenção terminou com falhas. Consulte os resultados do DISM e do SFC.
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
)
goto :eof

:disco
echo.
echo [1/2] Configuração do SysMain
if "%MODO_COMPLETO%"=="1" (
    echo [INFO] No modo completo, o SysMain não será alterado.
    goto confirmar_chkdsk
)
echo Desativar o SysMain pode afetar o carregamento de aplicativos.
choice /c SN /n /t 10 /d N /m "Deseja desativar o SysMain? (S/N, padrão N): "
if errorlevel 2 goto manter_sysmain
if errorlevel 1 goto desativar_sysmain
goto manter_sysmain

:desativar_sysmain
sc config SysMain start= disabled >nul 2>&1
if errorlevel 1 (
    echo [ERRO] Não foi possível configurar o SysMain para iniciar desativado.
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
    goto confirmar_chkdsk
)
sc query SysMain | findstr /r /c:": *4 " >nul
if not errorlevel 1 (
    net stop SysMain /y >nul 2>&1
    if errorlevel 1 (
        echo [AVISO] O início foi desativado, mas o serviço não parou nesta sessão.
        if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
        goto confirmar_chkdsk
    )
)
echo [OK] O SysMain foi configurado para iniciar desativado.
goto confirmar_chkdsk

:manter_sysmain
echo [INFO] SysMain mantido sem alterações.

:confirmar_chkdsk
echo.
echo [2/2] CHKDSK pode agendar uma verificação do disco na próxima inicialização.
choice /c SN /n /t 10 /d N /m "Deseja executar CHKDSK /f em %SystemDrive%? (S/N, padrão N): "
if errorlevel 2 goto chkdsk_cancelado
if errorlevel 1 goto executar_chkdsk
goto chkdsk_cancelado

:executar_chkdsk
echo O CHKDSK pode solicitar confirmação no idioma do Windows.
chkdsk "%SystemDrive%" /f
set "RESULTADO_COMANDO=%errorlevel%"
if "%RESULTADO_COMANDO%"=="0" (
    echo [INFO] CHKDSK terminou sem código de erro. Confira a saída acima para confirmar eventual agendamento.
) else (
    echo [AVISO] CHKDSK terminou com o código %RESULTADO_COMANDO%. Confira a saída acima.
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
)
goto :eof

:chkdsk_cancelado
echo [INFO] CHKDSK cancelado; nenhum comando foi executado.
goto :eof

:avancada
echo.
echo [1/2] Plano de energia
if "%MODO_COMPLETO%"=="1" (
    echo [INFO] No modo completo, o plano de energia não será alterado.
    goto confirmar_copilot
)
echo AVISO: o plano de Desempenho Máximo pode reduzir a bateria e aumentar o aquecimento.
choice /c SN /n /t 10 /d N /m "Deseja aplicar esse plano? (S/N, padrão N): "
if errorlevel 2 goto energia_ignorada
if errorlevel 1 goto configurar_energia
goto energia_ignorada

:configurar_energia
set "GUID_PLANO="
for /f "tokens=2 delims=:" %%A in ('powercfg -list ^| findstr /i "ximo Ultimate"') do (
    for /f "tokens=1" %%B in ("%%A") do set "GUID_PLANO=%%B"
)
if not defined GUID_PLANO (
    for /f "tokens=2 delims=:" %%A in ('powercfg -duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61') do (
        for /f "tokens=1" %%B in ("%%A") do set "GUID_PLANO=%%B"
    )
)
if not defined GUID_PLANO (
    echo [ERRO] Não foi possível localizar ou criar o plano de energia.
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
    goto confirmar_copilot
)
powercfg -setactive %GUID_PLANO% >nul 2>&1
if errorlevel 1 (
    echo [ERRO] Não foi possível ativar o plano de energia.
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
) else (
    powercfg -getactivescheme | findstr /i /c:"%GUID_PLANO%" >nul
    if errorlevel 1 (
        echo [ERRO] O Windows não confirmou a ativação do plano de energia.
        if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
    ) else (
        echo [OK] O Windows confirmou o plano de energia ativo.
    )
)
goto confirmar_copilot

:energia_ignorada
echo [INFO] Plano de energia mantido sem alterações.

:confirmar_copilot
echo.
echo [2/2] Política do Windows Copilot
echo A alteração grava uma política para o usuário atual e para o computador.
choice /c SN /n /t 10 /d N /m "Deseja aplicar a política para desativar o Windows Copilot? (S/N, padrão N): "
if errorlevel 2 goto copilot_ignorado
if errorlevel 1 goto configurar_copilot
goto copilot_ignorado

:configurar_copilot
reg add "HKCU\Software\Policies\Microsoft\Windows\WindowsCopilot" /v "TurnOffWindowsCopilot" /t REG_DWORD /d 1 /f >nul 2>&1
if errorlevel 1 (
    echo [ERRO] Não foi possível gravar a política do usuário atual.
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
) else (
    echo [OK] Política do usuário atual gravada.
)
reg add "HKLM\Software\Policies\Microsoft\Windows\WindowsCopilot" /v "TurnOffWindowsCopilot" /t REG_DWORD /d 1 /f >nul 2>&1
if errorlevel 1 (
    echo [ERRO] Não foi possível gravar a política do computador.
    if "%MODO_COMPLETO%"=="1" set "FALHA_MODO=1"
) else (
    echo [OK] Política do computador gravada.
)
goto :eof

:copilot_ignorado
echo [INFO] Política do Windows Copilot mantida sem alterações.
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
    echo [ERRO] Não foi possível liberar o endereço IP.
    set "FALHAS_REDE=1"
) else (
    echo [OK] Endereço IP liberado.
)
echo [2/3] Redefinindo Winsock...
netsh winsock reset
if errorlevel 1 (
    echo [ERRO] A redefinição do Winsock falhou.
    set "FALHAS_REDE=1"
) else (
    echo [OK] Redefinição do Winsock concluída.
)
echo [3/3] Redefinindo TCP/IP...
netsh int ip reset
if errorlevel 1 (
    echo [ERRO] A redefinição de TCP/IP falhou.
    set "FALHAS_REDE=1"
) else (
    echo [OK] Redefinição de TCP/IP concluída.
)
if "%FALHAS_REDE%"=="0" (
    echo [OK] As três etapas de redefinição de rede foram concluídas sem falhas reportadas.
) else (
    echo [AVISO] A redefinição de rede terminou com uma ou mais falhas; confira o resultado individual acima.
)
echo [INFO] Reinicie o computador se solicitado.
goto :eof

:rede_cancelada
echo [INFO] Redefinição de rede cancelada.
goto :eof

rem O modo completo so agenda reinicio se as etapas nao reportarem falhas.
:completo
set "MODO_COMPLETO=1"
set "FALHA_MODO=0"
cls
echo [INFO] Iniciando o modo completo. As etapas serão executadas em sequência.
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
echo [OK] Etapas do modo completo terminaram sem falhas reportadas.
echo Aplicativos podem impedir o reinício se houver trabalho não salvo.
set "CONTAGEM_REINICIO=60"
goto contar_reinicio

:cancelar_reinicio
echo [INFO] Reinício cancelado; nenhuma solicitação foi enviada ao Windows.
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
    echo [ERRO] O Windows recusou a solicitação de reinício.
    set "MODO_COMPLETO="
    pause
    goto menu
)
echo [INFO] Solicitação enviada. Aplicativos podem adiá-la para proteger arquivos não salvos.
set "MODO_COMPLETO="
goto finalizar

:finalizar
if defined CP_ORIGINAL chcp %CP_ORIGINAL% >nul 2>&1
endlocal & exit /b %CODIGO_SAIDA%
