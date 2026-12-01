# rkn-check

Утилита для быстрой проверки IP-блокировки, TLS/SNI (DPI) и «заморозки» 16 КБ (ТСПУ) на VPS и доменах.

## Запуск без скачивания (через GitHub)

### Linux / macOS (`rkn_check.sh`)

```bash
# Поднять временный маяк на проверяемом VPS (порт 8080, авто-UFW)
curl -sSL https://raw.githubusercontent.com/Zorahm/rkn-check/main/rkn_check.sh | bash -s -- server

# Проверить IP / домен с текущей машины
curl -sSL https://raw.githubusercontent.com/Zorahm/rkn-check/main/rkn_check.sh | bash -s -- 1.2.3.4

# Проверить домен с подменой SNI
curl -sSL https://raw.githubusercontent.com/Zorahm/rkn-check/main/rkn_check.sh | bash -s -- sync.example.com --sni ya.ru

# Проверить удалённо с другого сервера по SSH
curl -sSL https://raw.githubusercontent.com/Zorahm/rkn-check/main/rkn_check.sh | bash -s -- from root@ru-vps 1.2.3.4
```

### Windows PowerShell (`rkn_check.ps1`)

Если нет Linux-сервера в РФ, проверку можно запустить прямо из PowerShell на Windows (без WSL и сторонних утилит):

```powershell
# Проверить IP / домен
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Zorahm/rkn-check/main/rkn_check.ps1))) 1.2.3.4

# Проверить с подменой SNI
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Zorahm/rkn-check/main/rkn_check.ps1))) sync.example.com -Sni ya.ru
```

## Что проверяется

1. **Определение IP и AS** (`whois.cymru.com`).
2. **Тест 1/2 · Скачивание** (3 прогона, таймаут 12с): замеряет TCP/TLS-рукопожатие и объём скачанных данных — отлавливает обрывы и «заморозку» на ~4–40 КБ.
3. **Тест 2/2 · Короткие запросы** (`Range: bytes=0-2047`): проверяет прохождение мелких запросов.
4. **Вердикт**: `OK`, `TCP FREEZE 16 KB`, `TLS / SNI BLOCK`, `IP / PORT BLOCK` или `МАЛО ДАННЫХ`.
