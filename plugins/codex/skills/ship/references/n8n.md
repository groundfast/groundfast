# Deploy — N8N

N8N guarda workflow como JSON. O release é a promoção desse JSON entre instâncias, com as credenciais **fora** dele.

- **Exporte o workflow** da instância de origem (`Download` na UI, ou `n8n export:workflow --id=<id> --output=<arquivo>`) e commite o JSON no repo. Workflow que só existe dentro da instância desaparece junto com ela.
- **Credenciais nunca entram no JSON exportado.** Recrie-as na instância de destino pela UI e referencie por nome. Um export com credencial embutida é vazamento de segredo — trate como incidente, não como inconveniência.
- **Importe no destino** com `n8n import:workflow --input=<arquivo>` e deixe o workflow **desativado**. Ative depois do smoke.
- **Smoke**: dispare uma execução manual com payload representativo e confira a aba Executions. Um workflow ativo com trigger quebrado fica silencioso.
- **Rollback**: reimporte o JSON da versão anterior (está no repo) e desative a nova.
