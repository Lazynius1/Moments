# Listas de momentos e historias ajenas: arreglo en apps (fase 1) y reglas (fase 2)

Fecha: 2026-12-03. Afecta a iOS 2.34 y Android 1.4.1.

## El problema

Confirmado en producción el 2026-12-02. Cualquier usuario que puede ver un perfil puede **listar** `users/{uid}/moments` y `users/{uid}/stories` sin filtros. Así recibe todo:

- contenido de Mejores amigos, de listas personalizadas en las que no está y de Solo yo;
- historias caducadas (el archivo).

La lectura de un documento suelto sí se deniega bien.

La causa está en la regla. Evalúa `resource.data.get('audience', 'everyone')`, y en una consulta que no filtra por `audience` el motor usa el valor por defecto. No se puede endurecer la regla sin más: las apps listan sin filtro (anillos de historias, respaldo del perfil, feed de respaldo…) y dejarían de funcionar.

## Lo que verifica el motor de reglas (probado en el emulador)

Con una regla que lee `resource.data.audience` **sin** valor por defecto:

| Consulta | Resultado |
|---|---|
| sin filtro | rechazada |
| `audience == 'everyone'` | permitida |
| `audience in ['everyone','mutuals']`, siendo mutuo | permitida |
| `audience in [...,'bestFriends']`, sin ser mejor amigo | rechazada entera |
| `audience == 'customList'` + `customListId == / in [...]` de listas en las que está | permitida |
| listas en las que no está | rechazada |
| historias: `expirationDate > ahora` (regla con 1 h de margen) | permitida |
| historias: `expirationDate > ahora - 2 h` | rechazada |
| collectionGroup con `authorId in [...]` + `audience in [...]` | permitida si vale para todos los autores |

## Fase 1: cambios en las apps (esta versión)

Hay un helper nuevo en cada app:

- iOS: `Moments/Services/Privacy/VisibleContentQueries.swift`
- Android: `services/privacy/VisibleContentQueries.kt`

**Qué calcula.** Calcula el ámbito del lector frente a cada autor y lo guarda 2 minutos en caché:

- `everyone`, siempre;
- `mutuals`, si existe `users/{lector}/mutuals/{autor}`;
- `bestFriends`, con `checkIfBestFriend`, que lee el documento privado y, si no, la ficha pública;
- las listas personalizadas del autor en las que está el lector, con `customAudienceLists where members array-contains lector`.

**Qué consultas lanza.** Por cada lista de contenido ajeno lanza:

1. `audience in [permitidas]` (en historias, además `expirationDate > ahora`);
2. si el lector está en alguna lista: `audience == 'customList'` + `customListId in [listas]`.

Después fusiona los resultados sin duplicados, los ordena y aplica el límite.

**Casos especiales.**

- Si la primera consulta falla por permisos (la relación cambió), se repite solo con `everyone`.
- Para el dueño, la consulta queda como estaba.
- `custom` (personas sueltas, `customAudiences/{tipo}_{id}`) **no se lista**. El motivo: la regla necesita el id del documento. Ese contenido sigue llegando por el backend (`getProfileMomentsPage`, `getAuthorStoryBundle`…) y por lectura suelta. Solo deja de aparecer en los caminos de respaldo.

### Inventario y cambios

Consultas de lista sobre contenido de **otro** usuario. Las consultas propias (archivo, Nova, perfil propio) no cambian.

| Camino | iOS | Android | Cambio |
|---|---|---|---|
| Perfil, respaldo de `getProfileMomentsPage` (fijados + recientes); también feed de respaldo por autor y guardados antiguos | `FirestoreMomentsRepository.fetchMoments(for:)` | `FirestoreMomentsRepository.fetchMoments` | helper |
| Feed de respaldo por lotes (collectionGroup) | `FirestoreService.fetchMomentsFromUsersBatch` | `FirestoreService.fetchMomentsFromUsersBatch` | autores agrupados por audiencias: `authorId in` + `audience in` (≤ 30 combinaciones); listas por autor |
| Feed de respaldo por autor | `fetchMomentsFromUsersLegacy` → `fetchMoments` | `fetchMomentsFromUsersLegacy` | helper |
| Contador de «nuevos» en Siguiendo | `FirestoreService.fetchRecentMomentCounts` | igual | helper; además ya no cuenta archivados ni programados |
| Echo | `EchoService.fetchRecentMomentsFromAuthors` | igual | helper |
| Anillos de historias en avatares (sin backend) | `StoryRingResolverService.fetchFromFirestore` | igual | helper |
| Bandeja de respaldo, por autor | `FeedStoryRingCoordinator.checkUserStories`, `FirestoreStoriesRepository.fetchActiveStoriesLegacy` | `fetchActiveStoriesLegacy` | helper |
| Bandeja de respaldo, por lotes (collectionGroup de historias) | `fetchActiveStoriesBatch` | igual | las reglas siempre la rechazaban (solo admiten cadenas públicas): ahora va directo a la consulta por autor |
| Visor de historias y vista previa del anillo (respaldo de `getAuthorStoryBundle`; visor sin lista de anillos) | `StoryRepository.fetchActiveStories` | igual | helper |
| Precarga de imágenes de historias | `prefetchStoriesForUser` | igual | helper |
| Recalcular `storySummary` de otro usuario (leía todas sus historias y escribía su ficha) | `rebuildStorySummary` | igual | solo para el dueño |
| Cadena: primera parte en la colección del autor | `StoryViewerScreen.fallbackToCheckFirstPart` | `StoryViewerScreenChain.fallbackToCheckFirstPart` | añadido `audience == 'everyone'` |
| Cadenas (collectionGroup `chainId` + `audience == 'everyone'`) | varios | varios | sin cambios; ya eran verificables |
| Para ti, flujo global (collectionGroup `audience == 'everyone'`), solo como respaldo de `getFeedPage` | `ForYouDiscoveryService.fetchGlobalEveryoneMoments` | igual | **eliminado**: las reglas siempre lo rechazaban (no fija `authorId`). En Android, además, la excepción tumbaba todo el respaldo de «Para ti» |

**Android, privacidad en el cliente.** El respaldo del perfil (`filterMomentsForVisibility`) trataba `customList` y `onlyMe` como «todos» e **ignoraba «Ocultar mi contenido de»**. Ahora usa `PrivacyService.canUserViewMomentEnhanced`, la misma comprobación que el feed. Las reglas ya bloqueaban a quien está oculto.

**Backend.** Las funciones (`getFeedPage`, `getProfileMomentsPage`, `getStoryTray`, `getStoryRingPage`, `getAuthorStoryBundle`, mapa…) usan el SDK de administración y filtran en el servidor (`canViewerSeeMoment` / `canViewerSeeStory`, archivados y programados). No les afectan las reglas y no hay que tocarlas.

### Índices nuevos (`firestore.indexes.json`)

**Desplegados el 2026-12-03** (`firebase deploy --only firestore:indexes`, sin `--force`: no se borró ninguno de los 2 índices y 1 override que existen en producción y no están en el archivo). Sin ellos, las consultas nuevas fallarían por falta de índice.

- `moments` (colección): `audience + timestamp desc`; `audience + customListId + timestamp desc`.
- `moments` (collectionGroup): `authorId + audience + timestamp desc`.
- `stories` (colección): `audience` + `expirationDate`, combinado con `timestamp` asc y desc; y lo mismo con `customListId`.
- `customAudienceLists.members`: índice `array-contains` **de colección**. Hoy solo existe el de collectionGroup, y sin él falla la consulta que averigua en qué listas está el lector.


### Datos en producción

Recuento hecho el 2026-12-03:

- Todos los momentos tienen una audiencia válida.
- Hay 34 historias de mayo a julio de 2025 sin audiencia, o con «Todos» o «Mutuos» como texto. Todas están caducadas, así que no afectan a las consultas nuevas: las historias ajenas solo se listan activas.

## Fase 2: reglas (`firestore.fase2.rules`, SIN desplegar)

Cambios respecto a `firestore.rules`:

- `users/{uid}/moments`: `read` se separa en `get` (igual que ahora) y `list`. El dueño lista todo; los demás solo con `canListContentWithAudience`, que lee `audience` y `customListId` **sin** valor por defecto.
- `users/{uid}/stories`: igual. Además, la lista ajena exige `expirationDate > request.time - 1 h`; el margen de una hora es para móviles con el reloj atrasado. Las cadenas públicas (`isPublicStoryChain`) siguen como antes.
- `{path=**}/moments` (collectionGroup): `authorId` y `audience` sin valor por defecto, así que la consulta tiene que fijar los dos. El autor puede listar lo suyo (`authorId == uid` o `in [uid]`).
- `custom` y `onlyMe` nunca se listan para otros.

**Tests** (`npm run test:rules:fase2`, en `functions/`, con `JAVA_HOME` de openjdk@17):

- `tests/firestore-rules-fase2.test.cjs` reproduce las consultas nuevas de las apps y las antiguas, y ejecuta las nuevas contra `firestore.rules` y `firestore.fase2.rules`:
  - las nuevas funcionan con ambas y solo devuelven lo que corresponde (comprobado por ids para un mutuo, un mejor amigo y un seguidor normal);
  - con la fase 2 se rechazan las antiguas, pedir audiencias o listas ajenas, y las historias caducadas fuera del margen;
  - «Ocultar mi contenido de» bloquea también las nuevas;
  - las consultas del dueño y las de cadenas siguen funcionando;
  - con las reglas actuales, la fuga queda documentada.
- `tests/firestore-rules.test.cjs` usa ahora las consultas nuevas: 33/33 con `firestore.rules` y 33/33 con `RULES_PATH=…/firestore.fase2.rules`.

**Para activarla:** copiar `firestore.fase2.rules` sobre `firestore.rules`, pasar las dos baterías y desplegar solo las reglas. Hacerlo cuando la mayoría haya actualizado (ver abajo).

**Limitaciones que siguen en la fase 2:**

- En listas, los momentos **programados** y los **archivados** (`isArchived`) se evalúan con su valor por defecto. Las apps y el backend los filtran, pero la regla no puede.
  - Cerrarlo de verdad exige un campo que la consulta pueda fijar. Por ejemplo, `visibleFrom` (fecha de publicación) más `isArchived` siempre presente, con *backfill*, y después `isArchived == false` / `visibleFrom <= ahora` en las consultas ajenas.
  - Lo propongo para más adelante: requiere escribir en producción.
- **Lectura suelta de un momento archivado:** la regla `get` tampoco mira `isArchived`. Se podría añadir ya (`resource.data.get('isArchived', false) != true` para no dueños), porque en lecturas sueltas sí funciona. Lo dejo propuesto: puede afectar a enlaces o notificaciones a momentos archivados.

## Cuándo activar la fase 2: no hay mecanismo de versión mínima

Ninguna de las dos apps tiene comprobación de versión mínima ni aviso de actualización. Lo único que leen de `appConfig` es `appConfig/yearRecap`. Las dos apps sí guardan `deviceInfo.appVersion` en `users/{uid}`.

Propuesta, igual que con la migración de datos privados:

1. Publicar 2.34 / 1.4.1.
2. Unas semanas después, sacar la tabla de versiones activas: `deviceInfo.appVersion` de usuarios con `fcmTokenUpdatedAt` en los últimos 30 días.
3. Cuando la gran mayoría esté en 2.34+ / 1.4.1+, activar la fase 2.

Con la fase 2, a quien no haya actualizado le salen vacíos los anillos de historias de otros y los respaldos del perfil y del feed. No pierde datos ni se le cae la app: el feed, el perfil y la bandeja principales van por el backend y siguen funcionando.

Opcional para próximas veces: un aviso **suave** de actualización (`appConfig/minimumVersion` con `ios`/`android` y una hoja «Hay una versión nueva» descartable). Necesita textos en los 16 idiomas; no lo he añadido en esta versión.

## Otros hallazgos

- **Las capas ocultas se descargan enteras antes de las 22:00.** Las apps listan `hiddenLayers` y aplican el desbloqueo en la interfaz. Propuesta de arreglo en el servidor:
  - guardar el contenido de las capas programadas en un documento sellado, por ejemplo `hiddenLayers/{id}` sin `text`/`mediaURL` más `hiddenLayerContent/{id}`, que solo lee el autor;
  - un endpoint `getHiddenLayers(momentId)` que devuelva el contenido solo si `unlockAt <= ahora` y el lector puede ver el momento;
  - o bien la regla `allow read` con `resource.data.unlockAt <= request.time` y las consultas filtrando `unlockAt <= ahora`.
  - Los medios de Storage también tendrían que ir sellados (URL firmada desde el endpoint).
- **Historias de destacadas:** `users/{uid}/highlights/{id}/stories` solo comprueba `canViewContent`, no la audiencia original de la historia. Hay que decidir si una destacada debe respetar la audiencia de cada historia.
- **Guardados antiguos sin autor** (`SavedMomentsViewModel`, las dos apps): para recuperarlos recorren los momentos de 100–200 usuarios cualesquiera. Ahora va filtrado por audiencia, pero sigue siendo caro; conviene quitarlo o hacerlo por backend.
- **Sincronizar la caducidad de una cadena** (`updateChainExpirationInBackground`, las dos apps) escribe `expirationDate` en historias de otros usuarios. Las reglas ya lo impiden y el servidor (`onStoryChainContinued`) se encarga; se puede borrar del cliente.
- **Visor de historias en Android** (`StoryViewModel.fetchStoriesForUsers`): pide visualizaciones y reacciones de cada historia **antes** de filtrar por privacidad. Con el helper ya solo recibe historias visibles.
- **Código muerto que lista contenido ajeno sin filtro:** `fetchInitialMoments` / `fetchMoreMoments` (las dos apps) y `fetchStoriesPaginated`. Con la fase 2 fallarían; se pueden borrar.
