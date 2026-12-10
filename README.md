# script_labs — configuração das máquinas dos laboratórios

Script que deixa as máquinas dos laboratórios prontas para as aulas: instala os
programas, cria o usuário dos alunos e aplica as configurações de segurança.

- **Sistema:** Ubuntu 26.04 LTS Desktop, 64 bits (amd64)
- **Script:** [`setupifsul.sh`](setupifsul.sh). Os demais arquivos deste repositório são baixados por ele automaticamente.

---

## Visão geral do processo

```
 1. Máquina-template            2. Clonagem           3. Cada máquina do laboratório
 ┌──────────────────────┐      ┌────────────┐       ┌───────────────────────────────┐
 │ Instalar Ubuntu      │      │ TI clona a │       │ Ligar (reinicia sozinha 1 vez │
 │ Rodar o script       │ ───► │ template   │ ────► │ no primeiro boot)             │
 │ (~1 h, baixa tudo)   │      │ pela rede  │       │ Nome vem do FOG; definir o IP │
 └──────────────────────┘      └────────────┘       └───────────────────────────────┘
```

O script é rodado **uma única vez, na template**. As máquinas clonadas não
precisam rodar nada: no primeiro boot, cada uma gera sozinha a sua identidade
própria, reinicia uma vez e busca o seu nome no FOG.

---

## 1. Preparar a máquina-template

No terminal da template, logado como `ifsul`:

```bash
wget -qO setupifsul.sh https://raw.githubusercontent.com/alexorozco-ifsul/script_labs/main/setupifsul.sh
sudo bash setupifsul.sh
```

1. **Senha do `ifsul` (opcional):** para trocar a senha do administrador, crie
   antes, na mesma pasta do script, um arquivo `.env` com a linha
   `ROOT_PASS=novasenha`. O script aplica a senha ao `ifsul` e **apaga o arquivo**.
   Sem o `.env`, a senha atual do `ifsul` é mantida. A senha vai junto para todas
   as máquinas clonadas. Para trocá-la depois: `sudo passwd ifsul`.
2. O script roda sozinho, sem perguntas. Leva **cerca de 1 hora**, dependendo da rede.
3. No final aparece um resumo:
   - `Tudo certo. Reinicie a máquina para concluir.` → reinicie e siga para a clonagem;
   - `Etapas com FALHA` → veja [Quando algo falha](#quando-algo-falha).

> **Importante:** antes de clonar, confira que o resumo final não tem falhas e
> reinicie a template uma vez.

---

## 2. Clonar

Clone a template normalmente pela ferramenta de clonagem da TI. Não é preciso
preparar nada antes.

---

## 3. Em cada máquina do laboratório

1. **Ligue a máquina.** No primeiro boot depois da clonagem ela **reinicia
   sozinha uma vez** (leva alguns segundos a mais). Isso é esperado: é o serviço
   `identidade-clone` gerando a identidade própria da máquina (veja abaixo).
2. O **nome** da máquina é aplicado sozinho: depois do reinício, o serviço
   `nome-fog` consulta o FOG (`172.16.0.50`) pelo MAC da placa de rede e usa o
   nome cadastrado lá. Se o MAC não estiver cadastrado ou o FOG não responder, ele
   tenta de novo a cada boot.
3. Execute o script da TI que define o **IP**.

### O que é a "identidade própria"

Uma máquina clonada sai com dados internos iguais aos da template. O serviço
`identidade-clone` percebe que o hardware mudou (pelo UUID da placa-mãe ou da VM)
e gera novos:

- identificador da máquina (`/etc/machine-id`), usado pelo sistema e pelos logs;
- chaves de identificação do SSH.

Ele age só uma vez por máquina. Também age se a placa-mãe for trocada.

### Rodar o script de novo (opcional)

O script pode ser executado de novo em qualquer máquina, a qualquer momento, para
corrigir algo que falhou ou aplicar mudanças novas deste repositório. Ele não
pergunta nada e consulta o nome no FOG de novo:

```bash
wget -qO setupifsul.sh https://raw.githubusercontent.com/alexorozco-ifsul/script_labs/main/setupifsul.sh
sudo bash setupifsul.sh
```

**Etapas já concluídas são puladas** (aparecem como `[PULADA]`): roda só o que
falhou antes ou é novo no script. Isso vale também para máquinas onde uma versão
anterior do script já rodou, porque o script consulta o log das execuções
anteriores. Algumas etapas (pacotes, snaps, Packet Tracer, Python de IA, swap)
verificam sozinhas o que falta e por isso rodam sempre, mas só instalam o que
estiver faltando.

Para forçar uma etapa a rodar de novo:

```bash
sudo bash setupifsul.sh --ajuda                 # lista os nomes das etapas
sudo bash setupifsul.sh --refazer mongodb       # refaz só as etapas citadas
sudo bash setupifsul.sh --refazer               # refaz todas
```

---

## Quando algo falha

O script **não para** quando uma etapa falha: ele segue com as outras e, no fim,
lista as que falharam.

1. Veja o motivo no log: `/var/log/setupifsul.log`
   (os programas snap têm um log próprio: `/var/log/setupifsul-snaps.log`).
2. A causa mais comum é **queda de rede** ou um site fora do ar por alguns minutos.
3. Resolvido o problema, **rode o script de novo**. Ele refaz só o que falhou;
   o que já foi feito é pulado.

Rodar o script várias vezes na mesma máquina é seguro.

---

## Acesso remoto (SSH)

Depois do script, o SSH das máquinas aceita **somente o usuário `ifsul` com a
chave `ifsul_labs`**. Senha não funciona, e o `root` não entra por SSH. Para
comandos de administrador, use `sudo` (pede a senha do `ifsul`).

```bash
ssh -i ~/.ssh/ifsul_labs ifsul@<ip-da-maquina>
```

- A chave privada `ifsul_labs` é entregue à TI separadamente e **dá acesso a
  todas as máquinas**: guarde em local seguro e não compartilhe por e-mail
  ou chat.
- Cada máquina tem suas próprias chaves de identificação do SSH. Se uma máquina
  for clonada de novo, o SSH vai avisar `REMOTE HOST IDENTIFICATION HAS CHANGED`.
  Isso é esperado; para aceitar a nova identificação:

  ```bash
  ssh-keygen -R <ip-da-maquina>
  ```

---

## O que o script faz

### Programas

| Área | Programas |
|---|---|
| Redes | Cisco Packet Tracer 9.0.1, nmap, traceroute, net-tools |
| Programação | VS Code, Sublime Text, Eclipse, IntelliJ IDEA Community, Android Studio, Spring Tools, OpenJDK, Node.js, Git, Postman |
| Banco de dados | MySQL, MySQL Workbench, MongoDB (com `mongosh`), brModelo |
| Web | Apache, PHP |
| Ciência de dados | pandas, scikit-learn, matplotlib e seaborn no `python3` do Ubuntu |
| IA | TensorFlow e PyTorch, além de pandas, scikit-learn, matplotlib e seaborn, num ambiente próprio com o Python do Ubuntu (comando `python-ia`) |
| Contêineres | Docker e Docker Compose (cada aluno usa o seu, sem acesso de administrador) |
| Outros | LibreOffice, VLC, VirtualBox, Arduino IDE, Blender, Blockbench |

Os programas são instalados na **versão mais nova** disponível no momento em que
a etapa roda. A exceção é o Packet Tracer (versão fixa). Depois disso, o Ubuntu e
o snap mantêm os programas atualizados.

### Usuário dos alunos

- Usuário **`alunoinfo`**, senha **`alunoinfo`**.
- **A pasta pessoal é apagada a cada sessão:** ao sair da sessão (e ao ligar a
  máquina), tudo o que o aluno criou ou alterou some e a pasta volta ao padrão.
  Os alunos devem salvar trabalhos em pendrive ou na nuvem.
- Wallpaper do IFSul, teclado brasileiro e tema padrão aplicados a cada login.

### Outras configurações

- Usuário administrador `ifsul` escondido da tela de login.
- MySQL: usuário `root`, senha `root` (apenas acesso local, para as aulas).
- MongoDB: sem senha, apenas acesso local (`mongosh` na própria máquina).
- Pasta do Apache (`/var/www/html`) gravável pelo aluno e pelo PHP.
- Swap adicional de 20 GB.
- Atualizações de segurança automáticas mantidas; avisos de atualização para o
  usuário desativados.

### Não incluído

- **Veyon:** fica fora deste script por enquanto. No Ubuntu 26.04 (só Wayland)
  ele não permite controle remoto. Será instalado à parte quando isso for resolvido.
- Máquinas dos professores (Veyon Master): configuradas manualmente, fora deste script.

---

## Arquivos do repositório

| Arquivo | Uso |
|---|---|
| `setupifsul.sh` | O script |
| `ifsul_labs.pub` | Chave pública do SSH (vai para o usuário `ifsul` das máquinas) |
| `defaultsifsul.sh` | Padrões aplicados a cada login do aluno |
| `ifsul.png` | Wallpaper |
| `brmodelo.desktop`, `firefox_firefox.desktop` | Atalhos de menu |
| `veyon-ppa.asc`, `aluno-veyon-config.json`, `professor_public_key.pem` | Reservados para a instalação futura do Veyon |

> **Atenção:** este repositório é público e o script roda como root em todas as
> máquinas. Nunca adicione senhas, tokens ou chaves **privadas** aqui (o `.env`
> com a senha está no `.gitignore` e nunca deve ser enviado).
