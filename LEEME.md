# Smartbasic · Ventas y stock — cómo ponerlo a andar

Son 4 pasos. Toma unos 20 minutos la primera vez.

## 1. Crear la base de datos (Supabase, gratis)
1. Entra a supabase.com → **New project**. Nombre: `smartbasic`. Región: **East US**. Guarda la contraseña que te pide.
2. Cuando termine de crearse: menú izquierdo → **SQL Editor** → **New query**.
3. Abre `schema.sql`, copia todo, pégalo y toca **Run**. Debe decir *Success*.
   Esto crea las tablas, los permisos, el espacio para fotos y carga tus 22 productos con su stock.

## 2. Crear los dos usuarios (los PIN)
Menú → **Authentication** → **Users** → **Add user** → **Create new user**:
- Email `dueno@smartbasic.app`, contraseña = tu PIN (6 dígitos o más). Marca **Auto Confirm User**.
- Email `vendedor@smartbasic.app`, contraseña = el PIN de Andrés. Marca **Auto Confirm User**.

Para cambiar un PIN después: en esa misma lista, los tres puntos del usuario → **Reset password** no sirve con correos falsos; mejor borra el usuario y créalo de nuevo con el mismo correo.

## 3. Conectar la app
Menú → **Project Settings** → **API**. Copia:
- **Project URL** → pégala en `config.js` donde dice `url`.
- **anon public** key → pégala donde dice `anonKey`.

## 4. Publicarla en Vercel
Opción fácil (sin GitHub): en tu computadora, abre una terminal en esta carpeta y corre
```
npx vercel --prod
```
Te pide entrar a tu cuenta de Vercel y te da un link tipo `smartbasic.vercel.app`.

Opción con GitHub: sube esta carpeta a un repositorio y en vercel.com → **Add New → Project** → impórtalo. No necesita configuración: es una página estática.

## En el teléfono de Andrés
Abre el link en Chrome (Android) o Safari (iPhone) → menú **Compartir / ⋮** → **Agregar a pantalla de inicio**. Queda como una app.

## Qué ve cada uno
- **Vendedor:** Vender, Pedidos, Stock (sin costos), Chats con guion de venta, Cierre del día.
- **Dueño:** todo lo anterior + Resumen (ganancias, meta de diciembre, pago de Andrés), Gastos, Ajustes (tasas, metas, deliveries) y edición de productos con fotos.

## Pendientes en los datos precargados
- Costo del **cable Lightning** y de la **funda de silicón** (Stock → tocar el producto → Costo).
- Precio de la funda de silicón y del cargador Lightning están en $6 / $12 como provisionales.
- Las 10 AirPods Pro del pedido del 27 nov están juntas con las 10 que ya tenías. Si las ANC se venden a otro precio, crea un producto aparte y ajusta el stock.
- El stock es el del 22 nov + el pedido del 27. Si vendiste algo entre medio, corrígelo en Stock → producto → *Stock real contado*.
