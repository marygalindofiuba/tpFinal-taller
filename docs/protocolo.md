# Protocolo WebSocket

Cómo se comunican el servidor, el front y el simulador. Si hace falta cambiar algo, se cambia acá y se anota en decisiones.md. Lo que todavía falta definir está [al final](#pendientes).

*Lorenzo Kwiatkowski, 2026-12-18*

## Lo básico

- Una sola conexión por cliente, a `ws://localhost:4000/ws`. Sirve para todos los eventos.
- Cada mensaje es un JSON en un frame de texto.
- Las duraciones van en milisegundos y son relativas: `expires_in: 30000` es "te quedan 30 segundos". El servidor usa un reloj interno que el cliente no conoce, así que no mandamos la hora de vencimiento.
- Las fechas van en ISO 8601 (`2027-03-20T21:00:00Z`) y los precios en pesos, enteros.
- Los ids son strings y los genera el servidor.
- `data` se puede omitir en los pedidos que no llevan datos: es lo mismo que mandar `{}`. Si viene, tiene que ser un objeto.
- Un mensaje del cliente puede ocupar hasta 64 KB. Si se pasa, el servidor cierra la conexión sin responder. También la cierra si lo que llega no es WebSocket válido. Fuera de esos dos casos, un error nunca cierra la conexión.

Hay tres clases de mensajes.

Pedido, del cliente al servidor. El `ref` lo elige el cliente y no se repite en la misma conexión:

```json
{"type": "reserve", "ref": "7", "data": {"event_id": "e1", "category": "VIP", "quantity": 2}}
```

Respuesta, del servidor. Todo pedido recibe exactamente una, con el mismo `ref`:

```json
{"type": "reply", "ref": "7", "ok": true, "data": {}}
```

```json
{"type": "reply", "ref": "7", "ok": false, "error": "insufficient_stock"}
```

Notificación, del servidor. No lleva `ref` porque nadie la pidió:

```json
{"type": "position", "data": {"event_id": "e1", "position": 41}}
```

Entre un pedido y su respuesta pueden llegar notificaciones. Por eso el cliente busca la respuesta por `ref` y no por orden.

## Identificación

Usa lo que ya está en `Ticketera.Auth`: email y contraseña, un access token (JWT de 15 minutos) y un refresh token (7 días).

| Pedido | `data` | Respuesta | Errores propios |
|---|---|---|---|
| `register` | `name`, `email`, `password`, `role` (`buyer` u `organizer`) | `user` | `invalid_name`, `invalid_email`, `password_too_short`, `email_taken`, `invalid_role` |
| `login` | `email`, `password` | `user`, `access_token`, `refresh_token`, `activity` | `invalid_credentials` |
| `authenticate` | `access_token` | `user`, `activity` | `invalid_token`, `expired_token` |
| `refresh` | `refresh_token` | `access_token`, `refresh_token` | `invalid_refresh_token`, `expired_refresh_token` |
| `logout` | `refresh_token` | nada | |

`register` crea el usuario pero no lo deja identificado: después hay que hacer `login`. El rol se elige al registrarse y no cambia; para probar las dos partes se registran dos cuentas. El `name` es lo que ven los demás (el organizador en sus eventos, el comprador en el panel), así los emails no quedan a la vista. La conexión queda identificada con `login` o con `authenticate`. Antes de eso solo se aceptan `register` y `refresh`, y cualquier otro pedido devuelve `not_logged_in`.

El servidor saca el usuario y el rol del access token: el `user_id` de `sub` y el rol de un claim `role`. Como el token está firmado, el cliente no los puede cambiar, y el servidor no tiene que buscar el rol en cada pedido.

El token se verifica una sola vez, al identificarse. Si vence con la conexión abierta, la conexión sigue identificada: no hace falta volver a autenticarse cada 15 minutos. El token vencido solo importa al reconectar.

```json
{"type": "reply", "ref": "1", "ok": true, "data": {
  "user": {"user_id": "u1", "name": "Ana", "email": "ana@ejemplo.com", "role": "buyer"},
  "access_token": "eyJhbGciOi...",
  "refresh_token": "b64f0c...",
  "activity": []
}}
```

Un usuario puede tener varias conexiones abiertas (dos pestañas, por ejemplo). Sus notificaciones llegan a todas, y sigue ocupando un solo lugar en cada cola.

## Objetos que se repiten

`event`:

```json
{
  "event_id": "e1",
  "name": "Recital",
  "description": "Presentación del disco",
  "location": "Estadio Obras",
  "date": "2027-03-20T21:00:00Z",
  "organizer": "Productora Sur",
  "status": "on_sale",
  "sold_out": false,
  "categories": [
    {"category": "General", "price": 25000, "capacity": 500, "available": 120}
  ]
}
```

`status` es `draft`, `on_sale`, `ended` o `cancelled`. `organizer` es el nombre del organizador. Las categorías vienen de la más cara a la más barata y, si empatan, por nombre.

`access`, la situación del comprador en un evento. Es una de estas tres:

```json
{"status": "none"}
```

```json
{"status": "waiting", "position": 41}
```

```json
{"status": "admitted", "expires_in": 60000}
```

`reservation`:

```json
{"reservation_id": "r1", "event_id": "e1", "category": "VIP", "quantity": 2, "total": 90000, "expires_in": 30000}
```

`purchase`:

```json
{
  "purchase_id": "p1",
  "reservation_id": "r1",
  "event_id": "e1",
  "event_name": "Recital",
  "category": "VIP",
  "quantity": 2,
  "total": 90000,
  "purchased_at": "2026-12-20T18:30:00Z",
  "tickets": ["t1", "t2"]
}
```

`activity`, los eventos donde el comprador está esperando o habilitado. Si no tiene reserva, `reservation` es `null`:

```json
[{"event_id": "e1", "access": {"status": "waiting", "position": 41}, "reservation": null}]
```

## Pedidos del comprador

| Pedido | `data` | Respuesta | Errores propios |
|---|---|---|---|
| `list_events` | nada | `events`, los que están en venta | |
| `watch_event` | `event_id` | `event`, `access`, `reservation` | |
| `unwatch_event` | `event_id` | nada | |
| `join_queue` | `event_id` | `access` | `not_on_sale`, `sold_out`, `already_in_queue`, `already_admitted` |
| `leave` | `event_id` | nada | `not_in_queue` |
| `reserve` | `event_id`, `category`, `quantity` | `reservation` | `not_admitted`, `already_reserved`, `insufficient_stock`, `invalid_quantity`, `quantity_too_high`, `unknown_category`, `not_on_sale` |
| `cancel_reservation` | `event_id`, `reservation_id` | nada | `no_reservation`, `expired`, `payment_in_progress` |
| `confirm_purchase` | `event_id`, `reservation_id`, `payment` | `purchase` | `payment_rejected`, `invalid_card`, `no_reservation`, `expired`, `payment_in_progress`, `not_on_sale` |
| `get_activity` | nada | `activity` | |
| `list_purchases` | nada | `purchases` | |

Algunas aclaraciones:

- `watch_event` devuelve el estado completo y desde ahí manda los cambios de disponibilidad. Es lo que se pide al entrar a la pantalla de un evento. Los eventos en borrador no se ven: devuelven `unknown_event`.
- `join_queue` siempre pasa por la cola. Si hay lugar y nadie espera, la respuesta ya viene con `admitted`.
- `leave` sirve tanto para salir de la cola como para abandonar la compra. Si había una reserva, se cancela.
- `cancel_reservation` no quita la habilitación: se puede reservar otra cosa mientras quede tiempo.
- `payment` es el medio de pago: `{"method": "card", "card_number": "4000000000000001"}` o `{"method": "mp"}`. Las tarjetas son ficticias y cada una tiene un resultado fijo, así se puede probar cada caso a propósito: están en [Medios de pago de prueba](#medios-de-pago-de-prueba). En una reserva de precio 0 no hace falta mandarlo.
- Si el pago se rechaza, la reserva sigue activa y se puede volver a confirmar. Si vence mientras se procesa el pago, la respuesta es `expired` y no hay compra.
- Confirmar dos veces la misma reserva no duplica la compra: la segunda devuelve `payment_in_progress` o `no_reservation`.
- `reserve` rechaza con `quantity_too_high` si se piden más entradas que `max_per_reservation`.
- Comprar libera el lugar. Se puede volver a comprar en el mismo evento, pero haciendo la cola de nuevo.

## Pedidos del organizador

Solo sobre sus propios eventos. Si no, devuelven `forbidden`.

| Pedido | `data` | Respuesta | Errores propios |
|---|---|---|---|
| `create_event` | `name`, `description`, `location`, `date`, `settings` (opcional) | `event` | `invalid_name`, `invalid_location`, `invalid_date`, `invalid_max_buyers`, `invalid_buy_window`, `invalid_reservation_ms`, `invalid_max_per_reservation` |
| `update_event` | `event_id` y los campos que cambian, entre `name`, `description`, `location` y `date` | `event` | `not_draft`, `invalid_name`, `invalid_location`, `invalid_date` |
| `list_my_events` | nada | `events`, en cualquier estado | |
| `put_category` | `event_id`, `category`, `price`, `capacity` | `event` | `not_draft`, `invalid_category`, `invalid_price`, `invalid_capacity` |
| `remove_category` | `event_id`, `category` | `event` | `not_draft`, `unknown_category` |
| `open_sale` | `event_id` | `event` | `no_categories`, `invalid_status` |
| `end_sale` | `event_id` | `event` | `invalid_status` |
| `cancel_event` | `event_id` | `event` | `invalid_status` |
| `watch_panel` | `event_id` | `panel` | |
| `unwatch_panel` | `event_id` | nada | |

`update_event` y `put_category` solo funcionan en borrador: una vez abierta la venta, los datos del evento no cambian. `put_category` agrega la categoría o la reemplaza si ya existe.

- `date` es obligatoria al crear. Si es pasada o no está en formato ISO 8601, devuelve `invalid_date`.
- `description` es opcional: si no se manda, queda como texto vacío.
- `update_event` sin ningún campo para cambiar responde bien y devuelve el evento como está.
- En `create_event`, `update_event` y `put_category`, un campo que no existe devuelve `invalid_data`. Así un error de tipeo no pasa inadvertido.

`settings` son los parámetros de la venta. Los que no se mandan toman el valor por defecto, que es el de este ejemplo:

```json
{"max_buyers": 50, "buy_window_ms": 300000, "reservation_ms": 300000, "max_per_reservation": 4}
```

`max_buyers` es cuántos pueden estar habilitados a la vez, `buy_window_ms` cuánto dura la habilitación, `reservation_ms` cuánto dura una reserva y `max_per_reservation` cuántas entradas se pueden pedir en una reserva. Los dos primeros son los que ya usa `Ticketera.Events`, con los mismos valores por defecto.

Una reserva nunca dura más que la habilitación. Con los valores por defecto, si alguien reserva en el minuto 4 de su habilitación, la reserva vence un minuto después y no a los cinco.

`panel`:

```json
{
  "event_id": "e1",
  "status": "on_sale",
  "categories": [
    {"category": "General", "price": 25000, "capacity": 500, "available": 120, "reserved": 30, "sold": 350}
  ],
  "revenue": 8750000,
  "waiting": 840,
  "admitted": 100,
  "expired_reservations": 12,
  "sales": [
    {"purchase_id": "p1", "buyer": "Ana", "category": "General", "quantity": 2, "total": 50000, "purchased_at": "2026-12-20T18:30:00Z"}
  ]
}
```

## Medios de pago de prueba

El pago es simulado. Cada medio tiene un resultado fijo:

| Medio | `payment` | Resultado |
|---|---|---|
| Tarjeta 1 | `{"method": "card", "card_number": "4000000000000001"}` | Aprobado |
| Tarjeta 2 | `{"method": "card", "card_number": "4000000000000002"}` | Aprobado |
| Tarjeta 3 | `{"method": "card", "card_number": "4000000000000003"}` | Aprobado |
| Tarjeta 4 | `{"method": "card", "card_number": "4000000000000004"}` | Rechazado: `payment_rejected` |
| Tarjeta 5 | `{"method": "card", "card_number": "4000000000000005"}` | Rechazado: `payment_rejected` |
| Mercado Pago | `{"method": "mp"}` | Aprobado siempre |

Un número que no está en la lista devuelve `invalid_card` y no se intenta el pago. Un `method` que no es `card` ni `mp` devuelve `invalid_data`.

## Notificaciones

| Tipo | `data` | A quién |
|---|---|---|
| `availability` | `event_id`, `categories` (cada una con `category` y `available`) | Quienes hicieron `watch_event` |
| `position` | `event_id`, `position` | El que espera, si su posición cambió |
| `admitted` | `event_id`, `expires_in` | El habilitado |
| `access_expired` | `event_id` | El que se quedó sin tiempo para comprar |
| `reservation_expired` | `event_id`, `reservation_id` | El dueño de la reserva |
| `purchase_confirmed` | `purchase` | El comprador |
| `sold_out` | `event_id` | Quienes miran el evento o esperan |
| `event_closed` | `event_id`, `reason` (`ended` o `cancelled`) | Quienes miran, esperan, están habilitados o ya compraron |
| `panel` | `panel` | El organizador que hizo `watch_panel` |

- `availability`, `position` y `panel` se agrupan: como mucho uno cada 500 ms por evento. Con muchos destinatarios (los que esperan más los que miran el evento) el servidor espacia los envíos solo: 500 ms hasta 1.000 destinatarios, 1 s hasta 5.000 y 2 s por encima. Los valores se configuran en el servidor. El resto de las notificaciones sale en el momento.
- `availability` y `position` traen el valor actual, no la diferencia. Si el cliente se pierde uno, el siguiente lo corrige.
- En la notificación `panel`, `sales` trae solo las ventas nuevas desde el mensaje anterior. El historial completo viene en la respuesta de `watch_panel`.
- `purchase_confirmed` llega además de la respuesta a `confirm_purchase`. Sirve para las otras pestañas, o si la conexión se cortó durante el pago y ya volvió.
- `sold_out` se manda cuando no quedan entradas disponibles ni reservadas. Que `available` llegue a 0 no alcanza, porque una reserva puede vencer. Después de `sold_out` o `event_closed` la cola deja de existir.

## Reconexión

La cola, la habilitación y la reserva son del usuario, no de la conexión. Si se corta, todo sigue corriendo, incluidos los vencimientos.

Para volver, el cliente:

1. Abre otra conexión, esperando un poco más en cada intento fallido.
2. Manda `authenticate` con su access token. Si le responde `expired_token`, primero pide uno nuevo con `refresh`, y si el refresh token también venció, hace `login` con email y contraseña. En `activity` recibe su posición, su habilitación y su reserva actuales, y vuelve a recibir sus notificaciones.
3. Repite `watch_event` o `watch_panel` de lo que tenga en pantalla, porque eso sí se pierde con la conexión.

Si se cortó justo al confirmar una compra y no llegó la respuesta, `list_purchases` dice si se hizo: cada compra lleva su `reservation_id`.

Para que no se cierren las conexiones quietas (Cowboy las corta a los 60 segundos), el servidor manda un ping de WebSocket cada 30. El navegador lo contesta solo, así que el front no tiene que hacer nada.

## Errores generales

Los puede devolver cualquier pedido, además de los propios de cada uno.

| Error | Cuándo |
|---|---|
| `invalid_json` | El mensaje no es un JSON válido. Va con `ref: null` |
| `unknown_type` | No existe ese `type` |
| `invalid_data` | Falta un campo o es del tipo equivocado |
| `not_logged_in` | Todavía no se identificó |
| `already_logged_in` | Mandó `login` o `authenticate` con la conexión ya identificada |
| `forbidden` | Su rol no puede hacer eso, o el evento es de otro organizador |
| `unknown_event` | No existe el evento |
| `internal_error` | Falló algo del servidor. Conviene volver a pedir el estado antes de reintentar |

Un error nunca cierra la conexión. Los nombres son los mismos que usa el backend en `{:error, motivo}`, y el texto que ve el usuario lo pone el front.

## Ejemplo: una compra completa

`->` es del cliente y `<-` del servidor.

```
-> {"type": "authenticate", "ref": "1", "data": {"access_token": "eyJhbGciOi..."}}
<- {"type": "reply", "ref": "1", "ok": true, "data": {"user": {"user_id": "u1", "name": "Ana", "email": "ana@ejemplo.com", "role": "buyer"}, "activity": []}}

-> {"type": "join_queue", "ref": "2", "data": {"event_id": "e1"}}
<- {"type": "reply", "ref": "2", "ok": true, "data": {"access": {"status": "waiting", "position": 2}}}
<- {"type": "position", "data": {"event_id": "e1", "position": 1}}
<- {"type": "admitted", "data": {"event_id": "e1", "expires_in": 60000}}

-> {"type": "reserve", "ref": "3", "data": {"event_id": "e1", "category": "VIP", "quantity": 2}}
<- {"type": "reply", "ref": "3", "ok": true, "data": {"reservation": {"reservation_id": "r1", "event_id": "e1", "category": "VIP", "quantity": 2, "total": 90000, "expires_in": 30000}}}

-> {"type": "confirm_purchase", "ref": "4", "data": {"event_id": "e1", "reservation_id": "r1", "payment": {"method": "card", "card_number": "4000000000000004"}}}
<- {"type": "reply", "ref": "4", "ok": false, "error": "payment_rejected"}

-> {"type": "confirm_purchase", "ref": "5", "data": {"event_id": "e1", "reservation_id": "r1", "payment": {"method": "mp"}}}
<- {"type": "reply", "ref": "5", "ok": true, "data": {"purchase": {"purchase_id": "p1", "reservation_id": "r1", "event_id": "e1", "event_name": "Recital", "category": "VIP", "quantity": 2, "total": 90000, "purchased_at": "2026-12-20T18:30:00Z", "tickets": ["t1", "t2"]}}}
<- {"type": "purchase_confirmed", "data": {"purchase": {"purchase_id": "p1", "reservation_id": "r1", "event_id": "e1", "event_name": "Recital", "category": "VIP", "quantity": 2, "total": 90000, "purchased_at": "2026-12-20T18:30:00Z", "tickets": ["t1", "t2"]}}}
```

## Pendientes

- [ ] `Ticketera.Events` todavía no recibe `reservation_ms` ni `max_per_reservation`. Hay que sumarlos cuando se conecten las reservas al proceso del evento.
- [ ] `Event` no tiene una función para editar sus datos: falta para `update_event`.
- [ ] Qué se avisa si se cae el proceso de un evento y la conexión sigue abierta. Hoy ese proceso no se reinicia hasta que haya persistencia, así que depende de cómo se recupere y de qué decidamos hacer con las reservas y las colas.
