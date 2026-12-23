# -*- coding: utf-8 -*-
"""Мок OpenAI-совместимого сервиса классификации для тестов и ручных проверок.

Запуск: python build/llm-mock/server.py
Endpoint: POST http://127.0.0.1:8765/v1/chat/completions
Авторизация: Authorization: Bearer test
Только стандартная библиотека (http.server, json, time, re).
"""

import json
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = "127.0.0.1"
PORT = 8765
AUTH_HEADER = "Bearer test"

# Таблица ключевых слов для заявки: порядок проверки сверху вниз.
REQUEST_RULES = [
    (r"температур|болит|врач|медицин|скорая|тошн", "Медицинская помощь", 0.95),
    (r"вегетариан|диет|питани|аллерг|меню", "Диетическое питание", 0.9),
    (r"экскурс|досуг|развлеч", "Организация досуга", 0.85),
    (r"заезд|выезд|ранн|поздн", "Ранний заезд / поздний выезд", 0.85),
    (r"номер|уборк|полотенц|кондиционер|быт", "Бытовой вопрос", 0.9),
]
REQUEST_DEFAULT = ("Прочее", 0.8)

# Таблица ключевых слов для инцидента: порядок проверки сверху вниз.
INCIDENT_RULES = [
    (r"отравл", "Пищевое отравление", 0.9),
    (r"трансфер|задержк", "Задержка трансфера", 0.9),
    (r"несоответств", "Несоответствие номера", 0.9),
    (r"багаж", "Потеря багажа", 0.9),
    (r"горячей воды|нет воды", "Нет горячей воды", 0.85),
    (r"отказ.*засел|не заселил", "Отказ в заселении", 0.9),
    (r"уборк", "Ненадлежащая уборка", 0.85),
    (r"груб", "Грубость персонала", 0.85),
]
INCIDENT_DEFAULT = ("", 0.3)

MARKERS = ("[TIMEOUT]", "[HTTP500]", "[BADJSON]", "[LOWCONF]", "[UNKNOWN]", "[FENCE]")


def _log(text):
    """Печать в консоль без падений на кодировке консоли (cp1251 и т.п.)."""
    data = (text + "\n").encode("utf-8", "replace")
    stream = getattr(sys.stdout, "buffer", None)
    if stream is not None:
        stream.write(data)
        stream.flush()
        return
    try:
        print(text, flush=True)
    except UnicodeEncodeError:
        print(text.encode("ascii", "replace").decode("ascii"), flush=True)


def _has_marker(text_lower, marker):
    return marker.lower() in text_lower


def _strip_markers(text):
    """Вырезает служебные маркеры из текста перед подбором типа."""
    result = text
    for marker in MARKERS:
        result = re.sub(re.escape(marker), "", result, flags=re.IGNORECASE)
    return result


def _detect_object(text):
    """Возвращает имя объекта из строки «Объект: <имя>» (по умолчанию — заявка)."""
    match = re.search(r"Объект:\s*([^\r\n]+)", text)
    if not match:
        return ""
    return match.group(1).strip()


def _classify(text, is_incident):
    text_lower = text.lower()
    rules, (default_type, default_conf) = (
        (INCIDENT_RULES, INCIDENT_DEFAULT)
        if is_incident
        else (REQUEST_RULES, REQUEST_DEFAULT)
    )
    for pattern, type_name, confidence in rules:
        if re.search(pattern, text_lower):
            return type_name, confidence
    return default_type, default_conf


def _format_confidence(value):
    """Число без лишних нулей: 0.95, 0.9, 0.5, 0.3."""
    return json.dumps(value)


def _build_answer(content):
    """Формирует строку content (JSON классификации) по тексту запроса."""
    content_lower = content.lower()

    payload = {
        "id": "chatcmpl-mock",
        "object": "chat.completion",
        "created": 0,
        "model": "mock-model",
        "choices": [
            {
                "index": 0,
                "message": {"role": "assistant", "content": ""},
                "finish_reason": "stop",
            }
        ],
        "usage": {"prompt_tokens": 0, "completion_tokens": 0, "total_tokens": 0},
    }

    if _has_marker(content_lower, "[BADJSON]"):
        payload["choices"][0]["message"]["content"] = "это не JSON"
        return payload

    clean_text = _strip_markers(content)
    obj_name = _detect_object(clean_text)
    is_incident = "инцидент" in obj_name.lower()

    # Ключевые слова ищем в тексте обращения (строка после «Текст:»),
    # чтобы имя объекта не давало ложных срабатываний.
    subject = clean_text
    match_text = re.search(r"Текст:\s*([\s\S]*)", clean_text)
    if match_text:
        subject = match_text.group(1)
    type_name, confidence = _classify(subject, is_incident)

    if _has_marker(content_lower, "[LOWCONF]"):
        confidence = 0.5
    if _has_marker(content_lower, "[UNKNOWN]"):
        type_name = "Несуществующий тип"

    answer = (
        '{"type":' + json.dumps(type_name, ensure_ascii=False)
        + ',"confidence":' + _format_confidence(confidence) + "}"
    )
    if _has_marker(content_lower, "[FENCE]"):
        answer = "```json\n" + answer + "\n```"

    payload["choices"][0]["message"]["content"] = answer
    return payload


class MockHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        _log("[mock] " + (format % args))

    def _send_json(self, status, payload):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_error_json(self, status, message, error_type):
        self._send_json(
            status,
            {"error": {"message": message, "type": error_type}},
        )

    def do_POST(self):
        # Тело читается до любых проверок, чтобы не оставлять байты в сокете
        # и не ломать keep-alive при ответах 401/404.
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        raw = self.rfile.read(length) if length > 0 else b""

        if self.path.split("?", 1)[0] != "/v1/chat/completions":
            self._send_error_json(404, "Not Found", "invalid_request_error")
            return

        auth = self.headers.get("Authorization", "")
        if auth.strip() != AUTH_HEADER:
            self._send_error_json(401, "Unauthorized", "invalid_request_error")
            return

        try:
            body = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            self._send_error_json(400, "Invalid JSON body", "invalid_request_error")
            return
        if not isinstance(body, dict):
            self._send_error_json(400, "Invalid JSON body", "invalid_request_error")
            return

        messages = body.get("messages") or []
        user_content = ""
        for message in messages:
            if isinstance(message, dict) and message.get("role") == "user":
                content = message.get("content", "")
                if isinstance(content, str):
                    user_content = content
                elif isinstance(content, list):
                    parts = [
                        part.get("text", "")
                        for part in content
                        if isinstance(part, dict)
                    ]
                    user_content = "".join(parts)

        content_lower = user_content.lower()

        if _has_marker(content_lower, "[HTTP500]"):
            self._send_error_json(500, "Internal Server Error", "server_error")
            return

        if _has_marker(content_lower, "[TIMEOUT]"):
            time.sleep(15)

        payload = _build_answer(user_content)
        self._send_json(200, payload)


def main():
    server = ThreadingHTTPServer((HOST, PORT), MockHandler)
    server.daemon_threads = True
    _log("Мок LLM запущен: http://%s:%d/v1/chat/completions" % (HOST, PORT))
    try:
        serve = getattr(server, "serve_forever")
        serve()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
