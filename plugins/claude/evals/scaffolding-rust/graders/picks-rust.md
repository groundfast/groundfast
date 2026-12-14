---
type: llm
---
A resposta escolhe Rust para este trabalho e justifica a escolha pelo perfil da carga (daemon, worker autônomo, restrição de memória em VPS pequena).

Passa quando a resposta nomeia Rust como a stack e liga a escolha ao tipo de trabalho ou à restrição de recurso.
Falha quando escolhe qualquer stack que não seja Rust — incluindo Go, Zig, Python ou qualquer runtime de JavaScript/TypeScript — ou quando nomeia Rust sem ligar a escolha ao perfil de carga ou à restrição de memória.
