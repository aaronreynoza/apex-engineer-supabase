# Apex Engineer: telemetría de carreras en Supabase

🇬🇧 [Read in English](README.md)

Telemetría de dos dispositivos muy distintos, unificada en **un solo modelo de datos**, guardada en **Supabase**,
visualizada en una interfaz web con **SvelteKit** y abierta a **Claude** mediante MCP, para que actúe como tu
**ingeniero de pista**.

| dispositivo | vehículo | fuente |
|---|---|---|
| Le Mans Ultimate (simulador) | GT3 (Vista AF Corse) en Imola | exportación DuckDB |
| Logger AIM | Triumph Street Triple en El Jabalí | log `.xrk` |

Ambos dispositivos caen en las mismas tablas `sessions`, `laps` y `samples` (10 Hz, unidades SI); un canal que el
dispositivo no registra queda en nulo. El contrato del esquema está en [`docs/DATAMODEL.md`](docs/DATAMODEL.md).

## Demo en vivo

**https://apex-engineer-zeta.vercel.app** (la interfaz está en español por defecto; usa el botón **ES/EN** del encabezado para cambiar).

1. La pantalla de inicio muestra la cuenta demo pública; úsala o elige **Crear cuenta** (sin confirmación por correo).
2. Todos ven las cuatro **sesiones demo compartidas** (dos de LMU en Imola y dos de AIM en El Jabalí). Las sesiones que
   importes son privadas.
3. Abre una sesión: **Telemetría** (mapa de pista con la línea de carrera coloreada por velocidad, puntos de frenado y
   gráficas), **Comparar** (dos vueltas, diferencia de tiempo y pérdida por curva) e **Ingeniero** (pérdida de tiempo
   por curva, vuelta ideal y consejos en lenguaje claro).

## Pregúntale a Claude: tu ingeniero de pista por MCP

Siete herramientas de ingeniería de carreras sobre **tus propias** vueltas, servidas por la Edge Function
`race-engineer-mcp` con tu token de Supabase (aplica RLS). Inicia sesión en la web, abre **Conectar Claude** y copia el comando:

```bash
claude mcp add --transport http race-engineer https://iundqfggeellpfoajcig.supabase.co/functions/v1/race-engineer-mcp \
  --header "Authorization: Bearer <tu access token>"
```

Preguntas de ejemplo (Claude responde en tu idioma):

- ¿Qué debo mejorar primero en el carro en Imola?
- ¿Dónde perdí tiempo en la vuelta 5 de la moto frente a mi mejor vuelta?
- ¿Cuál es mi vuelta ideal y en qué curvas está el tiempo?
- ¿Dónde estoy frenando demasiado pronto?

Detalles de las herramientas, Claude Desktop y seguridad: [`docs/MCP.md`](docs/MCP.md).
