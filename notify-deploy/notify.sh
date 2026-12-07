#!/usr/bin/env bash
# Avisa o .env de um deploy: POST no endereço de ingestão, com o token do projeto.
#
# Quem chama (o action.yml) entrega tudo por variáveis de ambiente, nunca por argumentos nem
# por texto colado no script. Assim uma branch como `a"; rm -rf ~` é só texto, não comando.
#
#   ENV_TOKEN, ENV_ENVIRONMENT, ENV_SERVICE            obrigatórias
#   ENV_URL                                             base do .env (https://env.acme.example)
#   ENV_API_URL                                         a mesma base, lida só se ENV_URL vier vazia
#   ENV_BRANCH, ENV_COMMIT                              opcionais (commit vazio não é enviado)
#   ENV_FAIL_ON_ERROR                                   só "false" (qualquer caixa) tolera falha
#
# Entrada faltando ou url insegura é erro de configuração e sempre falha. Só a falha do aviso
# em si (API fora do ar, token recusado) obedece a ENV_FAIL_ON_ERROR.
#
# Nunca ligar `set -x`: o token passaria pelo log.
set -euo pipefail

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

for nome in ENV_TOKEN ENV_ENVIRONMENT ENV_SERVICE; do
  exige "$nome"
done

# Tira os espaços do começo e do fim (inclusive quebra de linha).
apara() {
  local texto="$1"
  texto="${texto#"${texto%%[![:space:]]*}"}"
  texto="${texto%"${texto##*[![:space:]]}"}"
  printf '%s' "$texto"
}

# A base do .env vem da entrada `url` ou, se ela estiver vazia, da variável ENV_API_URL do job.
# O caminho do aviso (/ingest/deploys) é detalhe desta action: quem usa informa só a base.
base="$(apara "${ENV_URL:-}")"
if [[ -z "$base" ]]; then
  base="$(apara "${ENV_API_URL:-}")"
fi
if [[ -z "$base" ]]; then
  erro "Informe a entrada url, ou defina a variável ENV_API_URL, com o endereço do .env (por exemplo, https://env.acme.example)."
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

# O token vai no cabeçalho: só por https, senão trafegaria em texto puro. `localhost` e
# `127.0.0.1` ficam liberados para os testes.
case "$base" in
  https://*) ;;
  http://localhost | http://localhost:* | http://localhost/* | http://127.0.0.1 | http://127.0.0.1:* | http://127.0.0.1/*) ;;
  *) erro "A url precisa começar com https:// (http:// só vale para localhost)." ;;
esac

endereco="$base$CAMINHO"

TMP_CORPO="$(mktemp)"
trap 'rm -f "$TMP_CORPO"' EXIT

# O `jq` escapa aspas, barras e quebras de linha. Commit vazio sai do corpo.
jq -n \
  --arg environment "$ENV_ENVIRONMENT" \
  --arg service "$ENV_SERVICE" \
  --arg branch "${ENV_BRANCH:-}" \
  --arg commit "${ENV_COMMIT:-}" \
  '$ARGS.named | if .commit == "" then del(.commit) else . end' >"$TMP_CORPO"

# O token entra por configuração lida do stdin (`-K -`), e não por `-H`, porque argumentos de
# processo aparecem em `ps`. O status HTTP sai no stdout (`--write-out`); as mensagens do curl
# vão para um arquivo e nunca ao log, para o aviso dizer só o que importa.
TMP_ERRO="$(mktemp)"
trap 'rm -f "$TMP_CORPO" "$TMP_ERRO"' EXIT

codigo_curl=0
status="$(printf 'header = "Authorization: Bearer %s"\n' "$ENV_TOKEN" | curl \
  --fail --silent --show-error --max-time 15 --retry 3 \
  -K - \
  -X POST \
  -H "Content-Type: application/json" \
  --data "@$TMP_CORPO" \
  --output /dev/null \
  --write-out '%{http_code}' \
  "$endereco" 2>"$TMP_ERRO")" || codigo_curl=$?

if [[ "$codigo_curl" -ne 0 ]]; then
  if [[ "$status" =~ ^[1-5][0-9][0-9]$ ]]; then
    falha "O .env recusou o aviso (HTTP $status). Confira a url, o token e os nomes enviados."
  fi
  falha "Não foi possível falar com o .env (curl código $codigo_curl). Confira a url e a rede."
fi

echo "Aviso enviado ao .env."
