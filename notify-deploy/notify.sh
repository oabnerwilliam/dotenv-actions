#!/usr/bin/env bash
# Avisa o .env de um deploy: POST no endereço de ingestão. Prova quem é de um de dois jeitos:
#   - com o token do projeto (ENV_TOKEN preenchido), ou
#   - sem segredo, com o JWT que o runner assina para o job (OIDC), quando ENV_TOKEN vem vazio.
#
# Quem chama (o action.yml) entrega tudo por variáveis de ambiente, nunca por argumentos nem
# por texto colado no script. Assim uma branch como `a"; rm -rf ~` é só texto, não comando.
#
#   ENV_ENVIRONMENT, ENV_SERVICE                        obrigatórias
#   ENV_TOKEN                                           token do projeto; vazio = modo sem segredo
#   ENV_PROJECT                                         identificador do projeto (UUID); opcional sem
#                                                       token (o .env só o dispensa para um repositório
#                                                       já confirmado), ignorado com token
#   ENV_URL                                             base do .env (https://env.acme.example)
#   ENV_API_URL                                         a mesma base, lida só se ENV_URL vier vazia
#                                                       (se as duas vierem vazias, vale PADRAO_URL)
#   ENV_BRANCH, ENV_COMMIT                              opcionais (commit vazio não é enviado)
#   ENV_FAIL_ON_ERROR                                   só "false" (qualquer caixa) tolera falha
#
# Sem token, o runner precisa oferecer a identidade do job: o workflow declara
# `permissions: id-token: write`, e o runner define ACTIONS_ID_TOKEN_REQUEST_URL e
# ACTIONS_ID_TOKEN_REQUEST_TOKEN. O JWT é pedido com audiência igual à base do .env.
#
# Entrada faltando, permissão faltando ou url insegura é erro de configuração e sempre falha. Só a
# falha do aviso em si (API fora do ar, credencial recusada, JWT não obtido) obedece a
# ENV_FAIL_ON_ERROR.
#
# Nunca ligar `set -x`: o token e o JWT passariam pelo log.
set -euo pipefail

# Localidade fixa: as classes e faixas das validações abaixo ([A-Za-z0-9], [:space:]) valem só
# para ASCII, igual em qualquer runner.
export LC_ALL=C

# O endereço oficial do .env, usado só como último recurso: quando a entrada `url` e a variável
# ENV_API_URL vêm vazias. Quem usa outro .env (ou testa localmente) informa `url`. Sem barra no fim.
# Se este endereço mudar, é preciso publicar uma nova versão da action.
PADRAO_URL="https://api.dotenv.tech"

erro() {
  echo "::error::$1" >&2
  exit 1
}

# Falha do aviso em si. Ponto único de decisão: com ENV_FAIL_ON_ERROR igual a "false" vira
# aviso e o passo termina verde; qualquer outro valor (inclusive vazio) falha, o lado seguro.
falha() {
  local ligado=1
  case "${ENV_FAIL_ON_ERROR:-true}" in
    [Ff][Aa][Ll][Ss][Ee]) ligado=0 ;;
  esac
  if [[ "$ligado" -eq 1 ]]; then
    erro "$1"
  fi
  echo "::warning::$1 (fail-on-error está desligado: o deploy segue)" >&2
  exit 0
}

# Confere que a entrada existe e não está vazia. `${!1:-}` lê a variável cujo nome veio em $1.
exige() {
  [[ -n "${!1:-}" ]] || erro "A entrada $1 é obrigatória e veio vazia."
}

for nome in ENV_ENVIRONMENT ENV_SERVICE; do
  exige "$nome"
done

# Credenciais entram numa configuração do curl lida do stdin: aspas, barra invertida ou quebra de
# linha nelas injetariam opções do curl. Credencial de verdade não tem nada disso.
perigosos='[[:cntrl:]"\\]'

if [[ -n "${ENV_TOKEN:-}" ]]; then
  modo="token"
  if [[ "$ENV_TOKEN" =~ $perigosos ]]; then
    erro "O token tem caracteres que não podem aparecer num token (aspas, barra invertida ou caractere de controle)."
  fi
else
  modo="oidc"
  if [[ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" || -z "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-}" ]]; then
    erro "A entrada token (ENV_TOKEN) veio vazia e o job não tem identidade OIDC. Informe o token ou, para avisar sem segredo, adicione ao job \`permissions: id-token: write\` (se o job já tem \`permissions:\`, inclua também as que ele usa, como \`contents: read\`)."
  fi
  if [[ "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" =~ $perigosos ]]; then
    erro "O token de pedido da identidade do job tem caracteres inválidos (aspas, barra invertida ou caractere de controle)."
  fi
  # O projeto é opcional: o .env o dispensa quando o repositório já foi confirmado por um primeiro
  # aviso. Se vier, ele vira cabeçalho: só o formato de um UUID passa, nada mais.
  if [[ -n "${ENV_PROJECT:-}" && ! "$ENV_PROJECT" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]; then
    erro "A entrada project não é um identificador de projeto (um UUID, mostrado no painel Aviso do pipeline do .env)."
  fi
fi

# Tira os espaços do começo e do fim (inclusive quebra de linha).
apara() {
  local texto="$1"
  texto="${texto#"${texto%%[![:space:]]*}"}"
  texto="${texto%"${texto##*[![:space:]]}"}"
  printf '%s' "$texto"
}

# A base do .env vem da entrada `url` ou, se ela estiver vazia, da variável ENV_API_URL do job e,
# se as duas estiverem vazias, do endereço oficial embutido (PADRAO_URL). O caminho do aviso
# (/ingest/deploys) é detalhe desta action: quem usa informa só a base.
base="$(apara "${ENV_URL:-}")"
if [[ -z "$base" ]]; then
  base="$(apara "${ENV_API_URL:-}")"
fi
if [[ -z "$base" ]]; then
  base="$PADRAO_URL"
  # Fica no log para quem tem outro .env e esqueceu o `url` perceber antes de a credencial sair.
  echo "::notice::Sem url nem ENV_API_URL: usando o endereço oficial do .env ($PADRAO_URL). Para outro .env, informe a entrada url."
fi

# Barras no fim não contam: https://env.acme.example/ é a mesma base.
while [[ "$base" == */ ]]; do
  base="${base%/}"
done

# Pergunta e fragmento não fazem sentido numa base.
case "$base" in
  *\?* | *\#*) erro "A url deve ser só a base do .env, sem ? nem # (por exemplo, https://env.acme.example)." ;;
esac

# Quem colou o endereço completo do formato antigo recebe uma explicação, em vez de um 404.
CAMINHO="/ingest/deploys"
case "$base" in
  *"$CAMINHO") erro "Informe só a base do .env, sem $CAMINHO: a action o acrescenta sozinha (por exemplo, https://env.acme.example)." ;;
esac

# A credencial vai no cabeçalho, então o host precisa ser exatamente o que a pessoa escreveu.
# Validar só o começo do texto não basta: em https://env.acme.example@outro.example o host de
# verdade é `outro.example` (o que vem antes do `@` é usuário), e o curl também trata `\` como `/`.
# Por isso um endereço não pode ter espaço, caractere de controle, `\` nem `@`.
#
# Só por https, senão a credencial trafegaria em texto puro. `localhost` e `127.0.0.1` (com porta
# opcional) ficam liberados em http, para os testes. O host é a parte entre `://` e a primeira
# `/` (ou `?`, ou `#`). Uso: exige_https_ou_local <endereço> <como chamá-lo na mensagem>.
exige_https_ou_local() {
  local endereco_testado="$1" rotulo="$2" host
  local proibidos='[[:cntrl:][:space:]\\@]'
  if [[ "$endereco_testado" =~ $proibidos ]]; then
    erro "$rotulo não é um endereço válido (sem espaços, barra invertida ou @)."
  fi
  case "$endereco_testado" in
    https://*)
      host="${endereco_testado#https://}"
      host="${host%%[/?#]*}"
      [[ "$host" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]+)?$ ]] ||
        erro "$rotulo não é um endereço válido (host inválido)."
      ;;
    http://*)
      host="${endereco_testado#http://}"
      host="${host%%[/?#]*}"
      [[ "$host" =~ ^(localhost|127\.0\.0\.1)(:[0-9]+)?$ ]] ||
        erro "$rotulo precisa começar com https:// (http:// só vale para localhost)."
      ;;
    *) erro "$rotulo precisa começar com https:// (http:// só vale para localhost)." ;;
  esac
}

exige_https_ou_local "$base" "A url"
if [[ "$modo" == "oidc" ]]; then
  exige_https_ou_local "$ACTIONS_ID_TOKEN_REQUEST_URL" "O endereço da identidade do job (ACTIONS_ID_TOKEN_REQUEST_URL)"
fi

endereco="$base$CAMINHO"

TMP_CORPO="$(mktemp)"
TMP_ERRO="$(mktemp)"
TMP_JWT="$(mktemp)"
trap 'rm -f "$TMP_CORPO" "$TMP_ERRO" "$TMP_JWT"' EXIT

# O `jq` escapa aspas, barras e quebras de linha. Commit vazio sai do corpo.
jq -n \
  --arg environment "$ENV_ENVIRONMENT" \
  --arg service "$ENV_SERVICE" \
  --arg branch "${ENV_BRANCH:-}" \
  --arg commit "${ENV_COMMIT:-}" \
  '$ARGS.named | if .commit == "" then del(.commit) else . end' >"$TMP_CORPO"

# Modo sem segredo: pede ao runner o JWT do job, com a base do .env como audiência (assim um JWT
# pedido para um .env não vale em outro). O token de pedido entra por `-K -`, como o token do
# projeto, e nunca por argumento. O JWT é mascarado no log assim que chega.
if [[ "$modo" == "oidc" ]]; then
  audiencia="$(jq -rn --arg a "$base" '$a | @uri' | tr -d '\r')"
  separador='?'
  [[ "$ACTIONS_ID_TOKEN_REQUEST_URL" == *\?* ]] && separador='&'

  codigo_curl=0
  status="$(printf 'header = "Authorization: bearer %s"\n' "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" | curl \
    --fail --silent --show-error --globoff --max-time 15 --retry 3 \
    -K - \
    --output "$TMP_JWT" \
    --write-out '%{http_code}' \
    "$ACTIONS_ID_TOKEN_REQUEST_URL${separador}audience=$audiencia" 2>"$TMP_ERRO")" || codigo_curl=$?
  if [[ "$codigo_curl" -ne 0 ]]; then
    if [[ "$status" =~ ^[1-5][0-9][0-9]$ ]]; then
      falha "O runner recusou a identidade do job (HTTP $status). Confira se o job tem permissions: id-token: write."
    fi
    falha "Não foi possível pedir a identidade do job ao runner (curl código $codigo_curl)."
  fi

  credencial="$(jq -r '.value // empty' "$TMP_JWT" 2>/dev/null | tr -d '\r' || true)"
  # Três partes em base64url. O que não tiver esse formato nunca vai a um cabeçalho nem ao log.
  if [[ ! "$credencial" =~ ^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$ ]]; then
    falha "O runner não devolveu uma identidade (JWT) válida para o job."
  fi
  echo "::add-mask::$credencial"
else
  credencial="$ENV_TOKEN"
fi

# A credencial entra por configuração lida do stdin (`-K -`), e não por `-H`, porque argumentos de
# processo aparecem em `ps`. O status HTTP sai no stdout (`--write-out`); as mensagens do curl
# vão para um arquivo e nunca ao log, para o aviso dizer só o que importa.
cabecalho_projeto=()
if [[ "$modo" == "oidc" && -n "${ENV_PROJECT:-}" ]]; then
  cabecalho_projeto=(-H "X-Project-Id: $ENV_PROJECT")
fi

# O .env responde 409 quando o aviso chega no meio de um cadastro (corrida entre o aviso e o
# fim de uma gravação): tentar de novo, até 3 vezes, resolve. Só o 409 repete aqui; timeout, 429
# e 5xx ficam com o `--retry` do curl.
tentativa=1
while :; do
  codigo_curl=0
  status="$(printf 'header = "Authorization: Bearer %s"\n' "$credencial" | curl \
    --fail --silent --show-error --globoff --max-time 15 --retry 3 \
    -K - \
    -X POST \
    -H "Content-Type: application/json" \
    ${cabecalho_projeto[@]+"${cabecalho_projeto[@]}"} \
    --data "@$TMP_CORPO" \
    --output /dev/null \
    --write-out '%{http_code}' \
    "$endereco" 2>"$TMP_ERRO")" || codigo_curl=$?
  if [[ "$codigo_curl" -ne 0 && "$status" == "409" && "$tentativa" -lt 3 ]]; then
    tentativa=$((tentativa + 1))
    sleep 2
    continue
  fi
  break
done

if [[ "$codigo_curl" -ne 0 ]]; then
  if [[ "$status" =~ ^[1-5][0-9][0-9]$ ]]; then
    dica=""
    if [[ "$status" == "401" && "$modo" == "oidc" && -z "${ENV_PROJECT:-}" ]]; then
      # Sem o project, o .env só reconhece um repositório já confirmado, em um único projeto.
      dica=" Uma das causas: sem a entrada project, o aviso só vale para um repositório já confirmado em um único projeto; no primeiro aviso, ou se o repositório está em mais de um projeto, informe project (o identificador mostrado no painel)."
    fi
    falha "O .env recusou o aviso (HTTP $status). Confira a url, o token ou o projeto e os nomes enviados.$dica"
  fi
  falha "Não foi possível falar com o .env (curl código $codigo_curl). Confira a url e a rede."
fi

echo "Aviso enviado ao .env."
