# Contrato REST: Búsqueda de Identidades y Menciones `@usuario` en Azure DevOps (`MCPSirweb`)

Este documento especifica el contrato esperado por el cliente Flutter (`AzureDevOpsService.searchIdentities` y `DevOpsMarkdownEditor`) para:

1. Buscar usuarios/identidades de Azure DevOps cuando el usuario escribe `@` en cualquier caja de comentarios.
2. Enviar menciones reales de Azure DevOps en comentarios (de modo que Azure DevOps enlace el usuario y dispare notificaciones por correo/campana).

---

## 1. Búsqueda de Identidades / Usuarios

### Endpoint

- **Método**: `GET`
- **Ruta**: `/tools/azure-devops/identities`
- **Autenticación**: Cabeceras estándar de Azure DevOps:
  - `X-AzDo-Pat: <pat>` (modo PAT)
  - `X-AzDo-Bearer: <token>` (modo Entra ID Bearer)
- **Accept**: `application/json`

### Query Parameters

| Parámetro | Tipo | Requerido | Descripción |
|-----------|------|-----------|-------------|
| `query` | `string` | No (default `""`) | Texto a buscar por nombre para mostrar, correo/UPN o alias (ej. `edu`, `eoliva`). Si es vacío, puede devolver los miembros más recientes/relevantes del proyecto. |
| `project` | `string` | No | Nombre del proyecto de Azure DevOps para priorizar miembros del proyecto/equipos (ej. `SirWeb`). |
| `top` | `int` | No (default `10`, máx `25`) | Número máximo de identidades a devolver. |

### Response Body (`ToolResult`)

#### Éxito (`200 OK`)

```json
{
  "success": true,
  "message": "3 identidades encontradas.",
  "data": [
    {
      "id": "a1b2c3d4-e5f6-7890-abcd-ef1234567890",
      "displayName": "Eduardo Oliva",
      "uniqueName": "eoliva@empresa.com",
      "descriptor": "aad.YzA5...",
      "imageUrl": "https://dev.azure.com/{org}/_apis/GraphProfile/MemberAvatars/aad.YzA5..."
    }
  ]
}
```

#### Campos de cada elemento en `data`

| Campo | Tipo | Requerido | Descripción |
|-------|------|-----------|-------------|
| `id` | `string` (GUID) | Sí | **LocalId / OriginId / IdentityId (GUID)** del usuario en Azure DevOps. Es el valor requerido por `data-vss-mention="version:2.0,{id}"`. |
| `displayName` | `string` | Sí | Nombre visible del usuario (ej. `Eduardo Oliva`). |
| `uniqueName` | `string` | No | Correo o UPN del usuario (ej. `eoliva@empresa.com`). |
| `descriptor` | `string` | No | Descriptor Graph de Azure DevOps (opcional). |
| `imageUrl` | `string` | No | URL del avatar del usuario (opcional). |

#### Errores esperados

- **`401 Unauthorized` / `403 Forbidden`**: Credencial de Azure DevOps inválida o expirada.
- **`404 Not Found` / `501 Not Implemented`**: Si el endpoint aún no existe en la instancia de `MCPSirweb`, el cliente Flutter degrada silenciosamente a sugerencias locales (participantes conocidos del Work Item: asignado, creador y autores de comentarios).

### Endpoint subyacente recomendado en Azure DevOps REST API

La opción recomendada y oficial que usa el propio portal web de Azure DevOps para `@menciones` es **Identity Picker**:

```http
POST https://dev.azure.com/{organization}/_apis/IdentityPicker/Identities?api-version=7.1-preview.1
Content-Type: application/json
```

Payload:

```json
{
  "query": "edu",
  "identityTypes": ["user"],
  "operationScopes": ["ims", "source"],
  "options": {
    "MinResults": 5,
    "MaxResults": 10
  },
  "properties": ["DisplayName", "SignInAddress", "Mail", "LocalId", "OriginId", "SubjectDescriptor"]
}
```

Mapeo de cada identidad devuelta en `results[0].identities`:
- `id`: `localId` (GUID de identidad IMS en Azure DevOps; preferido para `data-vss-mention`).
- `displayName`: `displayName`.
- `uniqueName`: `signInAddress` o `mail`.
- `descriptor`: `subjectDescriptor`.

*(Alternativa/fallback si el PAT no tiene scope de Identity Picker: `GET https://vssps.dev.azure.com/{organization}/_apis/identities?searchFilter=General&filterValue={query}&api-version=7.1` o miembros del proyecto vía Teams API).*

---

## 2. Formato de Menciones en Comentarios

Cuando el usuario selecciona una identidad con `id` (GUID) en el editor de Flutter, el cliente serializa la mención en el texto enviado al backend usando el estándar HTML de Azure DevOps:

```html
<a href="#" data-vss-mention="version:2.0,a1b2c3d4-e5f6-7890-abcd-ef1234567890">@Eduardo Oliva</a>
```

Si la mención proviene de una sugerencia local sin `id` (fallback cuando `/identities` aún no está desplegado), el cliente envía texto plano `@Eduardo Oliva`.

### Endpoints que reciben texto de comentarios

Los siguientes endpoints de `MCPSirweb` reciben `comentario` y deben **preservar intactas** las etiquetas `<a href="#" data-vss-mention="version:2.0,{GUID}">@Display Name</a>` al convertir Markdown a HTML (o, si el backend envía `format=markdown` nativo a Azure DevOps Comments API, convertir dichas etiquetas a `@<GUID>` en mayúsculas):

1. `POST /tools/azure-devops/workitems/{workItemId}/comentarios` (`comentario`)
2. `POST /tools/azure-devops/workitems/{workItemId}/estado` (`comentario`)
3. `PATCH /tools/azure-devops/workitems/{workItemId}` (`comentario`)
4. `POST /tools/azure-devops/workitems` (`comentario`)
5. `POST /tools/azure-devops/workitems/{workItemId}/adjuntos` (`comentario`)

### Nota sobre conversión Markdown → HTML en `MCPSirweb`

- Si `MCPSirweb` convierte el `comentario` de Markdown a HTML con Markdig (C#), **no se debe escapar** (`DisableHtml`) la etiqueta `<a href="#" data-vss-mention="version:2.0,{guid}">@...</a>` (o se debe sanitizar permitiendo exclusivamente `<a href="#" data-vss-mention="...">`).
- Con `data-vss-mention="version:2.0,{guid}"`, Azure DevOps reconoce automáticamente la mención, la renderiza como enlace clicable al perfil y envía la notificación correspondiente al usuario mencionado.
