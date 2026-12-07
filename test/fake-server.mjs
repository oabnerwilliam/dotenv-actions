// Servidor HTTP falso para testar a action sem rede de verdade.
//
// Uso: node test/fake-server.mjs <porta> <status> <arquivo-de-saida>
//
// Cada requisição recebida vira uma linha JSON no arquivo de saída:
//   {"method", "path", "authorization", "body"}
// Quando o servidor já está ouvindo, cria o arquivo "<arquivo-de-saida>.pronto", para o teste
// saber que pode começar. Responde sempre com o status pedido.
import { appendFileSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';

const [portText, statusText, outFile] = process.argv.slice(2);
const port = Number(portText);
const status = Number(statusText);

if (!Number.isInteger(port) || !Number.isInteger(status) || !outFile) {
  console.error('Uso: node fake-server.mjs <porta> <status> <arquivo-de-saida>');
  process.exit(2);
}

const server = createServer((request, response) => {
  const chunks = [];
  request.on('data', (chunk) => chunks.push(chunk));
  request.on('end', () => {
    const line = {
      method: request.method,
      path: request.url,
      authorization: request.headers.authorization ?? null,
      body: Buffer.concat(chunks).toString('utf8'),
    };
    appendFileSync(outFile, JSON.stringify(line) + '\n');
    response.writeHead(status, { 'Content-Type': 'application/json' });
    response.end(status < 300 ? '{"id":"x","environmentMatched":true,"serviceMatched":true}' : '{"error":"falso"}');
  });
});

server.listen(port, '127.0.0.1', () => {
  writeFileSync(`${outFile}.pronto`, 'ok');
});
