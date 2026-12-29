# ExysClean ☘️

![Versão 3.1](https://img.shields.io/badge/version-3.1-green)
![Linguagem Batch](https://img.shields.io/badge/language-Batch-blue)
![Windows 10 e 11](https://img.shields.io/badge/Windows-10%20%7C%2011-blue)
![Sem dependências externas](https://img.shields.io/badge/dependencies-none-brightgreen)

O **ExysClean** reúne tarefas de limpeza e manutenção do Windows em um único script Batch, usando ferramentas nativas do sistema. Foi pensado para rotinas práticas de suporte e para quem prefere entender o que será executado antes de confirmar.

> ⚠️ **Aviso:** execute somente se compreender os efeitos das opções. Algumas delas apagam arquivos ou alteram configurações do sistema. Salve seu trabalho e mantenha um backup dos dados importantes.

## — Visão geral ✨

O menu oferece sete opções independentes. A opção **Modo completo** percorre as opções de 1 a 4; ela não redefine a rede.

## — Funcionalidades ⚙️

| Opção | O que faz |
|---|---|
| **1. Limpeza do sistema** | Limpa o cache DNS, tenta esvaziar a Lixeira e limpa o cache de downloads do Windows Update e as pastas temporárias padrão. Tenta restaurar os serviços do Windows Update que estavam ativos antes da limpeza. |
| **2. Reparar o Windows** | Executa `DISM /StartComponentCleanup`, `DISM /RestoreHealth` e `sfc /scannow`, nessa ordem. Exibe o resultado individual de cada etapa. |
| **3. Otimização de disco** | Permite desativar o SysMain após confirmação e executar `chkdsk %SystemDrive% /f` após confirmação. O CHKDSK pode solicitar confirmação adicional e agendar a verificação para a próxima inicialização. |
| **4. Otimização avançada** | Permite solicitar o plano de energia Desempenho Máximo e gravar a política `TurnOffWindowsCopilot` para o usuário atual e para o computador. As duas ações pedem confirmação. |
| **5. Redefinir a rede** | Após confirmação, executa `ipconfig /release`, `netsh winsock reset` e `netsh int ip reset`. Exibe o resultado de cada comando e um resumo final. |
| **6. Modo completo** | Executa as opções 1 a 4. Se as etapas não reportarem falhas, inicia uma contagem de 60 segundos, que pode ser cancelada antes de enviar a solicitação de reinício. |
| **7. Sair** | Encerra o script. |

No modo completo, o SysMain e o plano de energia não são alterados automaticamente. A rede também não é redefinida. A política do Copilot e o CHKDSK mantêm suas confirmações.

## — Requisitos 🖥️

- Windows 10 ou Windows 11.
- Permissão de administrador.
- Utilitários nativos do Windows, como DISM, SFC, CHKDSK, `netsh` e `powercfg`.
- Nenhuma dependência externa.

Algumas opções podem ser limitadas pela edição do Windows ou por políticas da organização.

## — Instalação e execução 🚀

1. Baixe o repositório como ZIP ou clone-o:

   ```powershell
   git clone https://github.com/ExityyStw/ExysClean.git
   ```

2. Clique com o botão direito em `ExysClean.bat` e escolha **Executar como administrador**.
3. Leia as mensagens, responda às confirmações e selecione uma opção no menu.

## — Segurança e limitações 🛡️

> ⚠️ **Reinício:** o modo completo mostra uma contagem regressiva de 60 segundos. Pressione **C** para cancelá-la. Ao final, o script envia uma solicitação de reinício sem forçar o fechamento de aplicativos. O Windows ou um aplicativo pode adiar ou impedir o reinício para proteger arquivos não salvos.

> ⚠️ **Rede:** redefinir Winsock e TCP/IP pode interromper a conexão, desconectar VPNs e exigir a reconfiguração de IPs personalizados. Evite executar essa opção durante uma sessão remota sem um plano de recuperação.

- O ExysClean não cria pontos de restauração nem substitui backups.
- Arquivos em uso, protegidos ou sem permissão podem permanecer após a limpeza.
- O DISM pode obter arquivos de reparo do Windows Update ou de outra fonte configurada; a necessidade de internet depende dessa configuração.
- A busca do plano Desempenho Máximo reconhece nomes em português e inglês. Em outros idiomas, o script pode não localizar um plano existente e tentar criar uma cópia.
- A política do Copilot pode não afetar versões em que ele funciona como aplicativo independente; o efeito varia conforme a edição e o gerenciamento do Windows.
- O script não guarda os valores anteriores de SysMain, do plano de energia ou das políticas do Copilot. Portanto, não pode restaurá-los automaticamente ao estado exato anterior.
- A página de códigos do terminal é restaurada ao sair. A saída nativa do DISM e do SFC usa a página original do terminal.

## — Capturas de tela 📸

Ainda não há uma captura real da versão atual. O arquivo [img/code.png](img/code.png) é uma ilustração de código, não uma captura da interface em execução; por isso, não é apresentado como screenshot desta versão.

## — Detalhes técnicos 🔧

- Implementado em Batch, em um único arquivo principal.
- Verifica privilégios administrativos sem criar arquivos temporários.
- Preserva o estado dos serviços do Windows Update: só tenta iniciar os que estavam ativos e foram interrompidos com sucesso.
- Confere códigos de retorno das etapas críticas e impede o reinício automático do modo completo quando detecta falhas.
- Usa uma contagem regressiva própria do Batch antes de solicitar o reinício, sem a opção `/f`.
- A limpeza de `%TEMP%` aceita somente o diretório temporário padrão do perfil ou do Windows, após normalizar e validar o caminho.

---

Desenvolvido por **Exityy**. ☘️
