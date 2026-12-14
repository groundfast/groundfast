# Deploy — VPS / systemd

- **Binário ou bundle sobe pronto.** Build na máquina de dev ou em CI; o servidor recebe artefato, não código-fonte para compilar. Compilar em VPS de cliente gasta RAM que o serviço vai precisar.
- **Unit de systemd versionada no repo**, aplicada com `install`, não editada à mão no servidor. Mudança feita direto em `/etc` some no próximo provisionamento.
- **Deploy é atômico**: escreva o artefato novo ao lado, troque o symlink, `systemctl restart`. Sobrescrever binário em uso deixa a janela de falha aberta.
- **Smoke**: `systemctl status <unit>` mais um request real. `active (running)` sozinho só prova que o processo não morreu ainda.
- **Rollback**: aponte o symlink para o release anterior e reinicie. Mantenha os dois últimos releases em disco justamente para isso.
