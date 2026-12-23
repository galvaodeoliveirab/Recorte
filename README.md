![Recorte: capture a tela, destaque o que importa e compartilhe](docs/capa.png)

# Recorte

App de captura de tela para macOS, feito em Swift/SwiftUI, inspirado no CleanShot X. Roda só no seu Mac, sem nuvem.

## Recursos

- **Captura de área, janela e tela inteira** com tela congelada, lupa de pixels e medidas em tempo real
- **Captura com rolagem**: junta automaticamente uma página longa enquanto você rola. Aguenta subir e descer, rolagem rápida demais e cabeçalhos/rodapés fixos (como barras de cookies)
- **Miniatura flutuante** (estilo Quick Access): copiar, salvar, editar, fixar, apagar ou **arrastar direto para outro app**
- **Editor de anotações**: seta, retângulo, elipse, linha, caneta, marca-texto, texto, borrar (pixelate) e contador numerado
- **Fixar na tela**: a captura fica numa janela por cima de tudo, com zoom por rolagem ou pinça
- **OCR**: copia o texto de qualquer área da tela (Vision, pt-BR + en-US)
- **Histórico** visual de capturas, temporizador e "esconder ícones da mesa"
- **Gravação de tela em 4K UHD** com cursor, áudio opcional e câmera em PiP
- Toda captura de imagem é copiada automaticamente (PNG com DPI correto para telas Retina)

![Janela do Recorte com as formas de captura e as ferramentas](docs/recursos.png)

## Atalhos

| Atalho | Ação |
|---|---|
| ⌘⇧4 | Capturar área (Espaço alterna para janela) |
| ⌘⇧3 | Tela inteira |
| ⌘⇧8 | Janela |
| ⌘⇧0 | Captura com rolagem |
| ⌘⇧7 | Copiar texto (OCR) |
| ⌘⇧9 | Histórico |
| ⌘⇧5 ou ⌘⇧R | Abrir ou fechar a preparação em 4K, ou parar a gravação em andamento |

Os atalhos ⌘⇧3, ⌘⇧4 e ⌘⇧5 são os mesmos do print do macOS. Para o Recorte substituir o print do sistema, desligue os atalhos em **Ajustes > Teclado > Atalhos de Teclado > Capturas de Tela**.

## Ajustes e segundo plano

Abra o Recorte pelos Aplicativos (ou escolha **Ajustes…** no menu) para ver a janela com as funcionalidades e os ajustes. Isso funciona mesmo com ele já rodando.

- **Mostrar na barra de menu**: desligue para esconder o ícone. O Recorte continua em segundo plano e os atalhos continuam funcionando.
- **Iniciar com o Mac**: abre em segundo plano, sem mostrar a janela.

Fechar a janela não encerra o app. Para encerrar, use **Sair do Recorte**.

## Gravação em 4K

Escolha **Gravar tela em 4K** ou pressione **⌘⇧5** (ou **⌘⇧R**) com o ponteiro no monitor desejado. O painel de preparação começa com todas as fontes desativadas. Escolha as fontes e pressione **Iniciar gravação**.

- **Câmera (PiP)** inclui a câmera do Mac, uma webcam ou o iPhone disponível como Câmera de Continuidade. Atualize a lista com a seta circular. Arraste a prévia para reposicionar o rosto. A imagem da câmera fica incorporada no vídeo.
- **Microfone** permite escolher a entrada de voz. **Áudio do sistema** inclui o som dos aplicativos. Use fones ao gravar os dois para evitar eco.
- Autorize o acesso às fontes escolhidas quando solicitado pelo macOS.

Durante a gravação, a barra flutuante fica visível para você e é excluída do vídeo. Use os botões para silenciar ou reativar cada fonte escolhida, pausar, retomar ou parar. A pausa descarta vídeo e áudio, mas mantém os dispositivos conectados. A gravação também pode ser pausada pelo menu ou encerrada com **⌘⇧R**.

Ao parar, o Recorte salva o MP4 em `~/Pictures/Recorte` e mostra o arquivo no Finder. Quando você seleciona o microfone e o áudio do sistema, o Recorte combina os dois em uma única faixa AAC estéreo durante a gravação.

O vídeo usa H.264 em 3840 × 2160, com até 30 quadros por segundo. A tela inteira é ajustada sem cortes, com faixas pretas quando a proporção difere de 16:9. Em telas de menor resolução, a ampliação preserva o nível de detalhe original. O histórico do app continua exclusivo para imagens.

## Como compilar

Requer macOS 14+ e Xcode/Swift 5.10+.

```bash
scripts/make-cert.sh        # uma vez: certificado local para a permissão de Gravação de Tela persistir
scripts/build.sh --install  # compila, assina e instala em /Applications
scripts/test-recording.sh   # gera e verifica um MP4 sintético sem capturar a tela
scripts/test-stitcher.sh imagem.png   # testes do algoritmo da captura com rolagem
```

## Tecnologias

ScreenCaptureKit · AVFoundation · SwiftUI + AppKit · Vision (OCR) · Core Image · Carbon (atalhos globais) · Swift Package Manager
