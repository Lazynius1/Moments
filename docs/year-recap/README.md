# «Tu 2026 en Moments» — resumen anual

Experiencia a pantalla completa tipo historias (9 pantallas) con los datos del año del usuario.
Referencia visual exacta: `prototype.template.html` (ábrelo con datos reemplazando `__DATA__` por
`response.example.json → recap`; el prototipo real con datos se generó en `output/recap-preview/`).

## Backend

- `POST getYearRecap` (Functions v2, europe-southwest1, mismo patrón de auth que `getStoryOriginalAudio`).
  - Body: `{"timeZone": "<IANA del dispositivo>", "refresh": false}`
  - Respuesta: `{"available": false}` o `{"available": true, "recap": {...}}` (ver `response.example.json`).
  - Se calcula al abrirlo y se guarda en `users/{uid}/yearRecap/{year}` (caché de 6 h por zona horaria).
- Interruptor: `appConfig/yearRecap` (lectura pública):
  `{enabled: bool, year: 2026, availableFrom: Timestamp, availableUntil: Timestamp, previewUserIds: [uid], excludedUserIds: [uid]}`.
  Los clientes muestran los accesos si `previewUserIds` contiene al usuario, o si `enabled` y la fecha actual
  está dentro de la ventana. `excludedUserIds` (cuentas oficiales) no salen en «Tu gente».

## Campos de `recap`

| Campo | Notas |
|---|---|
| `moments.count/photos/videos/reels/carousels` | posts del año |
| `moments.first`, `moments.top` | `{id, thumbnailURL, date (ISO), reactions, location}`; `top` puede ser null |
| `moments.reactionsReceived`, `reactionsGiven`, `signatureReaction` | `signatureReaction` = id de reacción (p. ej. `feel` → ❤️), puede ser null |
| `stories.count/chains`, `stories.topSong` | `topSong` `{title, artist, artworkURL, count}` o null |
| `activeDays`, `longestStreak` | días distintos con publicación |
| `byMonth[12]`, `topMonth` (0–11), `activeHour` (0–23), `activeWeekday` (0 = lunes) | pueden ser null si no hay actividad |
| `places.distinct`, `places.top[{name,count}]`, `places.pins[{lat,lng}]` | |
| `topPeople[{userId, username, profileImageURL}]` | máx. 5; pantalla privada («Solo lo ves tú») |
| `echoes.count`, `echoes.places[]` | |
| `newFollowers`, `profileVisits` | pueden ser null |
| `personality` | `storyteller · explorer · nightOwl · earlyBird · inner · consistent · heart · original` |
| `isLight` | poca actividad → versión corta |
| `username`, `profileImageURL`, `year` | |

## Pantallas (orden; se saltan las que no tienen datos)

0. Intro (fondo `#0B1215`, filas de texto gigante en contorno desplazándose, grano, foto con anillo/gota de colores).
1. Números (lima): historias en grande, momentos, días activos, pegatina «+N seguidores nuevos».
2. Tu mes (morado): mes en vertical, gráfica de barras con rebote, polaroid del primer momento.
3. Tus lugares (mapa oscuro con pines que laten + top 3).
4. Tu gente (rosa): avatares orbitando, #1 en el centro, «🔒 Solo lo ves tú».
5. Momento estrella (crema): polaroid + explosión de corazones, reacciones recibidas/dadas/favorita.
6. Echoes (turquesa→azul, anillos).
7. Personalidad (carta que gira, brillo holográfico, nombre ajustado al ancho) + «Compartir mi personalidad».
8. Tarjeta final para compartir (sin nombres de otras personas) + «Compartir en historias» / «Más opciones».
   La banda sonora (`stories.topSong`) va entre 6 y 7 cuando exista.

Duraciones (ms): 5200, 5800, 6500, 6200, 6000, 6200, 5200, 7000, 9000. Tocar derecha/izquierda avanza/retrocede;
mantener pulsado pausa. Música: `recap_music.mp3` (original, sintetizada; sin derechos de terceros), en bucle.

Tipografías: Bricolage Grotesque (titulares y números, peso 800) e Instrument Serif Italic (palabras de acento).
Colores: lima `#C8FF3D`, rosa `#FF3DA5`, morado `#6B2BFF`, tinta `#0B1215`, crema `#FAF9F6`, naranja `#FF7A2F`,
azul `#1F5BFF`, turquesa `#00D1B2`.
