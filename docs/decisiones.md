# Decisiones de diseño

Lo que fuimos decidiendo y lo que falta decidir. Cada decisión lleva quién la tomó y cuándo (para las anteriores a este archivo, el autor y la fecha del commit o PR).

Si una decisión cambia, no la reescribimos: le agregamos abajo una línea `Cambio:` con fecha, quién y por qué, y la anotamos en el historial del final.

## Tomadas

### Núcleo puro, procesos aparte

La lógica está en módulos puros (`Inventory`, `Event`, `WaitingRoom`): reciben un estado y devuelven el nuevo. Los procesos OTP van en una capa aparte que guarda ese estado. Así la lógica se testea sin levantar procesos.

*Lorenzo Kwiatkowski, 2026-12-11 (`88fa516`)*

### Errores del usuario vs. bugs

Los errores que puede provocar un usuario (pedir más entradas de las que hay, reservar con la venta cerrada) devuelven `{:error, motivo}`. Lo que solo puede pasar por un bug nuestro no se valida: el proceso se cae y lo reinicia el supervisor. Por ejemplo, `Inventory.release/2` y `sell/2` fallan si se pasa más de lo reservado.

*Lorenzo Kwiatkowski, 2026-12-11 (`3caa2e4`, `88fa516`)*

### Las entradas disponibles se calculan

`Inventory` guarda capacidad, reservadas y vendidas, y calcula las disponibles. Así la regla capacidad = disponibles + reservadas + vendidas (3.3) no se puede romper. Si se piden más entradas de las disponibles, se rechaza todo el pedido.

*Lorenzo Kwiatkowski, 2026-12-11 (`88fa516`)*

### Ciclo de vida del evento

`:draft -> :on_sale -> :ended`, y se puede cancelar desde `:draft` u `:on_sale`. Las categorías solo se editan en `:draft`, porque la consigna no deja cambiar precio ni capacidad con la venta abierta (3.2). Liberar entradas funciona en cualquier estado, para poder soltar las reservas al cancelar o terminar.

*Lorenzo Kwiatkowski, 2026-12-12 (PR #2)*

### Precio entero, se permite 0

El precio es un entero mayor o igual a 0. La consigna no habla de entradas gratis, pero no vimos motivo para prohibirlas.

*Lorenzo Kwiatkowski, 2026-12-12 (PR #2)*

### Las entradas gratis no pasan por el pago

Una reserva de precio 0 se confirma directo, sin el pago simulado. No tiene sentido simular un cobro de $0 ni que se rechace.

*Lorenzo Kwiatkowski, 2026-12-13*

### Sala de espera con cola y conjunto

`WaitingRoom` usa una `:queue` para el orden y un `MapSet` para saber rápido si alguien ya está en la cola (nadie puede ocupar dos lugares, 3.5). Deja pasar de a lotes: hasta `batch_size` y nunca más que los lugares libres.

*Lorenzo Gebruers, 2026-12-12 (PR #1)*

### El núcleo no sabe de usuarios

`WaitingRoom` y `Reservation` solo reciben un `user_id`. Roles, permisos y login se resuelven antes de llamarlos, en la conexión o en el proceso del evento. Así no dependen de que esté hecha la parte de usuarios. Qué tiene que cumplir el `user_id` está [más abajo](#el-user_id).

*Lorenzo Kwiatkowski, 2026-12-13*

### Reservas: una reserva y la colección, por separado

`Reservation` es una sola reserva: usuario, evento, categoría, cantidad, vencimiento y estado (`:active`, `:confirmed`, `:cancelled`, `:expired`). `Reservations` guarda las de un evento y controla que cada usuario tenga como mucho una activa (3.3).

Ninguna de las dos toca el inventario ni el pago. Eso lo coordina el proceso del evento: reserva en `Event`, crea la reserva y la confirma si el pago sale bien. Si el pago se rechaza, la reserva sigue activa hasta que venza o se cancele (3.4).

*Lorenzo Kwiatkowski, 2026-12-13*

`Cambio:` 2026-12-13, Lorenzo Kwiatkowski. `Reservations` guarda solo las reservas activas, en un mapa por `user_id`: así la regla de una por usuario se cumple sola. Cuando una se confirma, se cancela o vence, sale de la colección y se le devuelve al proceso. La primera versión decía que `Reservations` también encontraba las vencidas; ya no: cada reserva tiene su propio timer (`Process.send_after`) que avisa al proceso cuando vence. Es más simple y avisa al milisegundo, lo que achica la ventana del rechazo de abajo.

### El tiempo es un entero en milisegundos

Las funciones reciben `now` en milisegundos del reloj monotónico. Los tests usan números fijos y encaja con `Process.send_after`. Ese reloj no sobrevive a un reinicio, pero las reservas tampoco tienen que hacerlo (4.3).

*Lorenzo Kwiatkowski, 2026-12-13*

### Vencimiento: se calcula y además se marca

Una reserva está vencida si `now >= expires_at`, aunque todavía figure `:active`. Confirmar o cancelar lo chequea primero, por si llega antes que el timer. Cuando el timer dispara, el proceso la marca `:expired` y libera las entradas.

*Lorenzo Kwiatkowski, 2026-12-13*

### Reserva nueva con una vencida sin marcar: se rechaza

Si un usuario tiene una reserva que ya pasó su `expires_at` pero el timer todavía no la marcó, una reserva nueva se rechaza con `:already_reserved`. Es un compromiso consciente: puede pasar, pero solo en el rato entre que vence y que el proceso procesa el mensaje del timer.

Ese rato es de milisegundos mientras el proceso del evento esté liviano. Con mucha carga, la casilla de mensajes se llena y puede estirarse. Para achicarlo, el proceso del evento no hace trabajo lento (persistencia, pago simulado): eso va a otros procesos.

*Lorenzo Kwiatkowski, 2026-12-13*

### Protocolo WebSocket

Está en [protocolo.md](protocolo.md): una sola conexión por cliente, mensajes JSON con `type`, `ref` y `data`, el login dentro del WebSocket y el pago simulado con tarjetas de prueba.

*Lorenzo Kwiatkowski, 2026-12-18*

### Límite de 64 KB por mensaje

El servidor tiene que recibir un mensaje entero en memoria antes de procesarlo, y Cowboy por defecto no pone límite: un solo cliente podría dejar sin memoria a todos los eventos. Los pedidos del protocolo ocupan unos cientos de bytes, así que 64 KB alcanza de sobra.

Cowboy corta la conexión antes de que el mensaje llegue a nuestro código, por eso no hay respuesta de error. El usuario no pierde su lugar en la cola ni su reserva, porque no dependen de la conexión.

*Lorenzo Kwiatkowski, 2026-12-24*

### El evento guarda el id y el nombre del organizador

`organizer` es el `user_id`, para saber quién puede administrar el evento. `organizer_name` es el nombre que ven los compradores. Queda copiado en el evento para no consultar a los usuarios cada vez que se muestra uno. Hoy el nombre de un usuario no se puede cambiar; si algún día se puede, hay que actualizar también sus eventos.

*Lorenzo Kwiatkowski, 2026-12-24*

### Validar la forma aparte de las reglas

`EventParams` controla la forma de los pedidos del organizador: que estén los campos, que sean del tipo correcto y que no sobre ninguno. Las reglas del evento, como el nombre vacío o el precio negativo, siguen en `Event`, y las de la configuración de venta, en `Events`. Así cada regla está en un solo lugar.

La excepción es que la fecha sea futura: depende de la hora actual, y `Event` no la conoce. Se controla en `EventParams`, que la recibe como argumento.

*Lorenzo Kwiatkowski, 2026-12-24*

## El `user_id`

Lo usan `WaitingRoom` y `Reservation`. Quien haga la parte de usuarios tiene que entregar un id que:

- Sea un string no vacío (como ya usan los tests y `organizer` en `Event`).
- Sea único: dos personas nunca comparten id.
- Sea siempre el mismo para la misma persona, al reconectarse y en todos los eventos. Sin esto no se puede cumplir que una reconexión no cambie la posición en la cola (3.5, 3.6).
- Lo asigne el servidor, nunca el cliente.
- Se guarde en la persistencia, porque las compras quedan asociadas a él (4.3).

El núcleo solo lo compara con `==`. El rol (organizador o comprador) no va en el id: se consulta aparte para validar permisos.

*Lorenzo Kwiatkowski, 2026-12-13*

## Decisiones implementadas en esta versión

### Procesos OTP por evento

La aplicación inicia un `Registry` único y un `DynamicSupervisor`. Cada evento
se ejecuta en su propio `Ticketera.EventServer`, identificado por su id; así,
las llamadas a un evento se serializan en un proceso y los eventos son
independientes. El proceso es temporal: no se reinicia automáticamente porque
todavía no hay persistencia desde la cual reconstruir su estado sin perder
cambios. Al agregar persistencia, se debe revisar esta política de reinicio.

### Admisión a la sala de espera

El `EventServer` conserva la cola FIFO y los compradores habilitados. La
capacidad concurrente y la duración de la habilitación se configuran al crear
el evento; los valores por defecto son 50 compradores y cinco minutos. La
reconexión de un usuario habilitado devuelve el vencimiento vigente y no crea
otro lugar. Al salir o vencer el turno, se libera el lugar y se admite al
siguiente usuario. Los IDs deben ser asignados por el servidor antes de llamar
a esta API. La notificación WebSocket de admisión queda pendiente.

## Por decidir

- [ ] Qué usamos para la persistencia.
- [ ] Qué pasa con las reservas y las salas de espera si se cae un proceso o se reinicia la app (4.3).
- [ ] `WaitingRoom.position/2` y `leave/2` recorren toda la cola. Con 10.000 usuarios puede pesar: optimizarlo o anotarlo como limitación.

## Historial de cambios

Fecha, quién, qué decisión y qué cambió.

- 2026-12-13, Lorenzo Kwiatkowski, "Reservas: una reserva y la colección, por separado": `Reservations` guarda solo las activas por `user_id`, y el vencimiento lo avisa un timer por reserva en lugar de que la colección busque las vencidas.
