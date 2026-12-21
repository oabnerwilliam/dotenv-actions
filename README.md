# dotenv-actions

Actions públicas do GitHub para usar com o [.env](https://github.com/oabnerwilliam/dotenv), o gerenciador de ambientes de homologação.

| Action | O que faz |
|---|---|
| [`notify-deploy`](notify-deploy/README.md) | Avisa o .env, ao fim de um deploy, qual branch de qual serviço foi para qual ambiente, com um token ou, sem segredo, pela identidade do job (OIDC) |

Uso: `uses: oabnerwilliam/dotenv-actions/<action>@v2`. As versões (`v2`, `v2.1.0`) valem para o repositório inteiro.

## Licença

[MIT](LICENSE).
