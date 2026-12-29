# ExysClean

Script Batch interativo para executar tarefas pontuais de limpeza e manutenção do Windows usando ferramentas nativas. O ExysClean não instala dependências de terceiros e pede permissões de administrador porque algumas opções alteram serviços, políticas e configurações do sistema.

## — Funcionalidades

O menu oferece sete opções:

1. **Limpeza do sistema:** limpa o cache DNS, tenta esvaziar a Lixeira, remove arquivos de `SoftwareDistribution\Download` e arquivos temporários de `%TEMP%` e `%WINDIR%\Temp`. Os serviços do Windows Update necessários são parados apenas se estiverem ativos e são iniciados novamente apenas se já estavam ativos. Arquivos em uso ou sem permissão podem permanecer.
2. **Reparar o Windows:** executa `DISM /StartComponentCleanup`, `DISM /RestoreHealth` e `sfc /scannow`, nessa ordem. O script informa os códigos de retorno e não declara sucesso geral quando uma etapa retorna falha.
3. **Otimização de disco:** permite solicitar a desativação do SysMain, com opção negativa por padrão, e executar `chkdsk %SystemDrive% /f` após confirmação. O CHKDSK pode solicitar confirmação adicional e agendar a verificação para a próxima inicialização; confira a saída da ferramenta para saber o resultado.
4. **Otimização avançada:** permite solicitar o plano de energia Desempenho Máximo e gravar a política `TurnOffWindowsCopilot` para o usuário atual e para o computador. Ambas as alterações são opcionais e começam com a resposta negativa. A disponibilidade e o efeito das políticas podem variar conforme a versão, edição e gerenciamento do Windows.
5. **Redefinir a rede:** após confirmação, executa `ipconfig /release`, `netsh winsock reset` e `netsh int ip reset`. A liberação do endereço IP pode interromper a conectividade; VPNs e configurações personalizadas podem exigir reconfiguração.
6. **Modo completo:** executa as opções de limpeza, reparo, disco e otimização avançada, nessa ordem. Para reduzir alterações inesperadas, o SysMain e o plano de energia não são modificados automaticamente, e o CHKDSK mantém a confirmação explícita. A política do Windows Copilot também solicita confirmação. Se uma etapa reportar falha, o reinício automático não é agendado.
7. **Sair:** encerra o script.

## — Requisitos

- Windows 10 ou Windows 11.
- Prompt de Comando e utilitários nativos do Windows, incluindo DISM, SFC, CHKDSK, `netsh`, `powercfg` e `fltmc`.
- Permissões de administrador para iniciar o script. Algumas opções também podem ser limitadas por edição do Windows ou por políticas da organização.

## — Como executar

1. Baixe ou clone este repositório.
2. Clique com o botão direito em `ExysClean.bat` e selecione **Executar como administrador**.
3. Leia os avisos, responda às confirmações e escolha uma opção no menu.

O modo completo solicita um reinício com contagem de 60 segundos somente se as etapas não reportarem falhas. O comando não força o fechamento de aplicativos: programas com arquivos não salvos podem adiar ou impedir o reinício. Se a solicitação for agendada, a tecla **C** tenta cancelá-la.

## — Segurança e limitações

- Revise o código antes de executar qualquer script que altere o sistema. O ExysClean não cria pontos de restauração nem substitui backups.
- A limpeza pode não remover arquivos em uso ou protegidos; uma execução sem erros reportados não garante que todos os arquivos foram excluídos.
- As opções de DISM, SFC e CHKDSK podem levar bastante tempo. Não feche a janela enquanto os comandos estiverem em execução.
- A opção de rede pode desconectar o computador. Não a execute durante uma sessão remota sem um plano para restabelecer a conexão.
- Alterações de energia, SysMain e política do Copilot são opcionais. Leia as confirmações antes de prosseguir.
- O script guarda a página de códigos ativa, usa UTF-8 durante a interface e tenta restaurar a página original ao sair.
- As mensagens de resultado refletem os códigos de retorno disponíveis; para CHKDSK, confira também a saída nativa para confirmar se uma verificação foi agendada.
- O DISM pode precisar obter arquivos de reparo do Windows Update ou de uma fonte configurada no computador; a necessidade de internet depende dessa configuração.
- A busca do plano Desempenho Máximo reconhece nomes em português e inglês. Em outro idioma, o script pode não localizar um plano existente e tentar criar uma cópia.
- A política de registro do Copilot pode não afetar versões em que o Copilot funciona como aplicativo independente; o efeito também depende da edição e do gerenciamento do Windows.
- O script não guarda os valores anteriores de SysMain, do plano de energia ou das políticas do Copilot. Portanto, não pode restaurá-los automaticamente ao estado exato anterior; anote-os antes de confirmar alterações.

## — Imagem de referência

![Ilustração de um trecho de código do ExysClean](img/code.png)

A imagem é ilustrativa e mostra uma versão anterior do menu; as opções e confirmações descritas neste README correspondem ao script atual.

## — Detalhes técnicos

- Implementado em Batch, sem dependências externas.
- Usa labels e sub-rotinas (`call`) para organizar o fluxo em um único arquivo.
- Verifica privilégios administrativos com `fltmc` sem criar arquivos temporários.
- Verifica códigos de retorno de operações críticas e valida a ativação do plano de energia.
- Mantém os serviços do Windows Update no estado ativo/inativo observado antes da limpeza, quando consegue consultar o estado.

---

Desenvolvido por **Exityy**.
