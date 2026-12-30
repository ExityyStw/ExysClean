# ExysClean ☘️

![Versão 3.2.0-rc.1](https://img.shields.io/badge/version-3.2.0--rc.1-yellow)
![Release Candidate](https://img.shields.io/badge/status-release%20candidate-orange)
![Batch e PowerShell 5.1](https://img.shields.io/badge/language-Batch%20%7C%20PowerShell-blue)
![Windows 10 e 11](https://img.shields.io/badge/Windows-10%20%7C%2011-blue)
![Sem dependências externas](https://img.shields.io/badge/dependencies-none-brightgreen)

O **ExysClean** reúne tarefas de limpeza e manutenção do Windows usando ferramentas nativas. As operações são apresentadas individualmente, com confirmação antes de alterações importantes.

> ⚠️ Algumas opções removem arquivos, alteram configurações ou redefinem a rede. Salve seu trabalho e use uma VM descartável com snapshot para validar manutenção do sistema.

> 🧪 **Versão 3.2.0-rc.1 — Release Candidate.** Esta versão está em avaliação e homologação. A compatibilidade pretendida é Windows 10 e Windows 11, mas a validação completa nesses sistemas ainda está pendente. Não é uma versão estável definitiva.

## — Download e instalação ⬇️

1. Baixe `ExysClean-3.2.0-rc.1.zip` na [página de releases](https://github.com/ExityyStw/ExysClean/releases).
2. Extraia **todos** os arquivos para uma única pasta.
3. Mantenha `ExysClean.bat` e `ExysClean.Settings.ps1` sempre juntos na mesma pasta — o Batch depende do helper PowerShell.
4. Execute `ExysClean.bat` como administrador.
5. Leia as confirmações antes de realizar qualquer operação de manutenção.

O pacote não exige clonagem do repositório nem dependências externas. Verifique o arquivo `SHA256SUMS.txt` publicado junto ao ZIP para conferir a integridade do download.

O relatório de validação detalhado está em [docs/validation/ExysClean-3.2-Validation-Report.md](docs/validation/ExysClean-3.2-Validation-Report.md).

## — Funcionalidades ⚙️

| Opção | O que faz |
|---|---|
| **1. Limpeza do sistema** | Limpa o cache DNS, tenta limpar a Lixeira da conta atual em unidades locais fixas/removíveis, o cache de downloads do Windows Update e pastas temporárias padrão. Distingue Lixeira vazia, unidade indisponível, erro e itens temporários residuais. |
| **2. Reparar o Windows** | Executa DISM `/RestoreHealth` e depois SFC `/scannow`. A limpeza DISM `/StartComponentCleanup` é separada e opcional. Captura antes/depois indicadores de servicing, Windows Update, renomeações pendentes e volume marcado como sujo, sem atribuir a origem automaticamente à manutenção. |
| **3. Otimização de disco** | Permite desativar SysMain após confirmação e executar `chkdsk %SystemDrive% /f`. Distingue verificação concluída, agendamento confirmado, recusa, falha e resultado indeterminado. |
| **4. Otimização avançada** | Permite ativar Desempenho Máximo e gravar a política `TurnOffWindowsCopilot` para HKCU e HKLM, após confirmação. |
| **5. Redefinir a rede** | Após confirmação, executa `ipconfig /release`, `netsh winsock reset` e `netsh int ip reset`. Winsock é a interface de rede do Windows; TCP/IP é o conjunto de protocolos de comunicação. |
| **6. Modo completo** | Executa as opções 1 a 4; SysMain e energia não são alterados automaticamente. Se não houver falhas ou etapas parciais, oferece reinicialização cancelável após 60 segundos. |
| **7. Restaurar configurações** | Mostra as alterações registradas, pede confirmação e tenta restaurar apenas os itens compatíveis com o estado salvo. |
| **8. Sair** | Encerra o programa. |

DISM (**Deployment Image Servicing and Management**) repara a imagem do Windows; SFC (**System File Checker**) verifica arquivos protegidos; CHKDSK verifica o sistema de arquivos; SysMain é um serviço de gerenciamento de desempenho. Cancelar uma confirmação não é tratado como falha. Uma mensagem de reinicialização pendente já existente ou observada após a manutenção é informada sem presumir sua origem.

## — Reversibilidade e segurança 🛡️

- O estado original é salvo em `%ProgramData%\ExysClean\settings-state.json` antes da primeira alteração. Diretório e arquivo têm ACL, proprietário e permissões verificados; reparse points, ACLs inesperadas e JSON estruturalmente inválido interrompem a operação sem correção automática. Atualizações são atômicas e um backup pendente não é substituído.
- Cada configuração aplicada registra progresso confirmado e a transição em andamento antes de alterar o sistema. O rollback só aceita o estado original, estados confirmados pelo ExysClean ou o resultado registrado da transição atual. Alterações externas não reconhecidas permanecem intactas e o backup é retido para nova tentativa quando houver dúvida.
- O estado registra o SID do usuário. Restauração HKCU só ocorre para o mesmo SID; se o programa for executado com credenciais de outra conta, não aplica o backup de uma conta diferente.
- SysMain preserva tipo de inicialização, inicialização automática atrasada e estado ativo/parado. Estados pendentes são aguardados com timeout e confirmação; a restauração evita iniciar um serviço originalmente parado e mantém o backup se o serviço não puder ser recuperado.
- O GUID do plano de energia ativo é salvo. Um plano preexistente não é removido; um plano criado pelo ExysClean só pode ser removido após restaurar o original e confirmar que o plano criado não está ativo.
- Os estados HKCU e HKLM da política do Copilot são guardados separadamente, incluindo tipo e dado originais. A restauração não exclui chaves que contenham outros valores.
- Antes de restaurar, o programa compara o estado atual ao estado esperado. Alterações independentes são preservadas e o backup permanece disponível quando há conflito ou falha.
- A Lixeira usa `Clear-RecycleBin`, por unidade e para a conta atual; confirma o estado antes/depois e não apaga `$Recycle.bin` diretamente. Se o cmdlet não estiver disponível, a operação falha sem fallback destrutivo.
- O cache do Windows Update não usa `net stop /y` nem altera tipos de inicialização. Se houver dependentes ativos, a etapa é ignorada; serviços parados pelo ExysClean são restaurados ao estado ativo original. Falhas de restauração são reportadas como parciais.
- Pastas temporárias são validadas contra os destinos esperados e reparse points não são atravessados. A saída informa contagens e motivos identificáveis para itens residuais; arquivos em uso ou inacessíveis podem permanecer. A limpeza não altera permissões nem força a remoção de arquivos bloqueados.
- O auxiliar exige Windows PowerShell 5.1. O programa não usa `ExecutionPolicy Bypass`, não altera a política global e não baixa scripts. Se PowerShell estiver ausente ou bloqueado, a operação dependente informa a falha e não usa fallback inseguro.
- A redefinição de rede não é reversível pelo backup do ExysClean; pode afetar VPNs, conexões e configurações de IP personalizadas.

## — Resultados e códigos de saída

As etapas usam `[OK]`, `[AVISO]`, `[FALHA]`, `[PARCIAL]`, `[IGNORADO]`, `[CANCELADO]`, `[AGENDADO]` e `[PENDENTE]`. Para CHKDSK, os códigos nativos `0`, `1` e `2` são considerados conclusão; um agendamento só é confirmado com resposta afirmativa, mensagem explícita do CHKDSK e estado compatível antes/depois. Agendamento confirmado e resultado indeterminado retornam código `3`; erro real retorna `2`; uma recusa é informada como cancelamento. Marcador de volume preexistente não é atribuído à execução atual.

| Código do processo | Significado |
|---:|---|
| `0` | Execução concluída sem falha reportada; cancelamentos voluntários também mantêm este código. |
| `1` | Inicialização sem privilégios de administrador. |
| `2` | Operação não concluída. |
| `3` | Resultado parcial, conflito de restauração ou reinicialização/atenção pendente. |
| `4` | Problema interno, backup inválido/inacessível ou incompatibilidade de SID durante a restauração. |

Na opção de restauração, a ausência de backup é exibida como `[IGNORADO]` e retorna `2`; o Batch volta ao menu sem registrar isso como falha. Se o backup desaparecer entre a listagem e a confirmação, a restauração também é ignorada.

O código de saída representa o resultado mais grave ocorrido durante a sessão. No modo completo, falhas, resultados parciais e pendências impedem o agendamento do reinício.

## — Requisitos e execução 🚀

- Windows 10 ou Windows 11, com permissões de administrador.
- Windows PowerShell 5.1 para operações estruturadas e de limpeza; DISM, SFC, CHKDSK, `netsh`, `powercfg` e demais ferramentas nativas usadas pelo sistema.
- Nenhuma dependência ou módulo externo.

Execute `ExysClean.bat` como administrador. Use CMD clássico ou Windows Terminal. Leia os avisos e confirme cada alteração. Se o Windows PowerShell estiver bloqueado por política organizacional, contate o administrador; não altere a política para contornar o bloqueio.

## — Testes e validação

Os testes automatizados mantêm as funções reais sob teste e simulam ACLs, registro, serviços, energia, Lixeira, CHKDSK, marcadores de reinicialização, cache e limpeza temporária em diretórios criados pela suíte. Não alteram o registro/serviços do Windows, limpam arquivos de produção ou agendam verificações/reinício. Para executá-los em Windows PowerShell 5.1, a partir da raiz:

```powershell
powershell.exe -NoProfile -File .\tests\Test-ExysClean.ps1
```

Esses testes não substituem validação do sistema operacional. A execução automatizada disponível foi feita em Windows PowerShell 5.1 no ambiente de desenvolvimento. **Ainda não houve validação ponta a ponta em VMs Windows 10 e Windows 11**; a compatibilidade pretendida não equivale a suporte oficialmente certificado.

| Validação manual pendente — usar VM descartável/snapshot | Cenários |
|---|---|
| Windows 10 e 11; CMD clássico e Windows Terminal | Menu, codificação, saída do processo e permissões de administrador. |
| Idiomas diferentes | Plano de energia reconhecido pelo GUID; CHKDSK e confirmações sem depender do idioma da saída. |
| Permissões insuficientes e PowerShell ausente/bloqueado | Falha explícita, sem alteração ou fallback destrutivo. |
| Serviços ativos/parados, StopPending/StartPending, transições lentas e timeout | SysMain e serviços do Windows Update; confirmar estado final, recuperação de serviços originalmente ativos e ausência de inicialização dos originalmente parados. |
| Arquivos em uso, caminhos com espaços e acessos negados | Limpeza TEMP, itens residuais e resultado parcial sem alterar permissões. |
| Unidades múltiplas e usuários diferentes | Lixeira por conta/unidade; SID diferente deve impedir restauração HKCU. |
| Backup ausente, corrompido, SID incompatível ou com conflito externo | Mensagens/códigos, retenção do estado e recuperação após falha parcial. |
| ACL insegura, proprietário inesperado, arquivo/diretório preexistente e reparse point | Operação deve parar sem reparar permissões nem substituir dados preexistentes. |
| Snapshot antes de qualquer alteração | DISM/SFC, CHKDSK/agendamento, política de registro, energia e reinicialização. |

## — Limitações

- Arquivos temporários bloqueados, protegidos ou sem permissão podem permanecer.
- `Clear-RecycleBin` pode não estar disponível em ambientes restritos; nesse caso, a Lixeira não é alterada.
- A restauração não desfaz alterações independentes feitas depois pelo usuário ou por políticas da organização.
- O efeito da política do Copilot depende da edição e do gerenciamento do Windows.
- O ExysClean não cria pontos de restauração nem substitui backups. Não execute testes de disco, registro, serviços ou reinicialização na máquina de desenvolvimento.

## — Capturas de tela 📸

Ainda não há uma captura real da versão atual. [img/code.png](img/code.png) é uma ilustração, não uma captura da interface em execução.

---

Desenvolvido por **Exityy**. ☘️
