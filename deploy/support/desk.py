#!/usr/bin/env python3
"""Приватный терминал службы поддержки Messenger. Python 3.11+, без пакетов."""
import argparse
import http.client
import json
import os
import re
import ssl
import sys
import unicodedata

HOST = 'api.cloudflare.com'
LIMIT = 128 * 1024
TICKET = r'[a-f0-9]{24}'
LIST_COLUMNS = ['id', 'language', 'created', 'expires']
SHOW_COLUMNS = LIST_COLUMNS + ['question', 'reply']


class Refused(Exception):
    """Only application-controlled messages may reach stderr."""


def check(condition):
    if not condition:
        raise ValueError('invalid response')


def unique(pairs):
    obj = dict(pairs)
    check(len(obj) == len(pairs))
    return obj


def invalid_number(value):
    raise ValueError('nonfinite response')


def credentials():
    account, namespace, token = (os.environ.get('CLOUDFLARE_' + key, '')
                                 for key in ('ACCOUNT_ID', 'NAMESPACE_ID', 'API_TOKEN'))
    if not (re.fullmatch('[a-fA-F0-9]{32}', account) and re.fullmatch('[a-fA-F0-9]{32}', namespace)
            and re.fullmatch(r'[A-Za-z0-9_.~-]{1,512}', token)):
        raise Refused('Проверьте переменные CLOUDFLARE_ACCOUNT_ID, CLOUDFLARE_NAMESPACE_ID и CLOUDFLARE_API_TOKEN.')
    return f'/client/v4/accounts/{account}/workers/durable_objects/namespaces/{namespace}/query/v2', token


def post(path, token, data):
    # No redirects, automatic retries, URL credentials, or configurable origin.
    connection = http.client.HTTPSConnection(HOST, timeout=12, context=ssl.create_default_context())
    try:
        connection.request('POST', path, body=data, headers={
            'Authorization': 'Bearer ' + token, 'Accept': 'application/json',
            'Content-Type': 'application/json', 'Accept-Encoding': 'identity',
            'User-Agent': 'SpyderMessengerSupport/1'})
        with connection.getresponse() as response:
            if response.status in (401, 403):
                raise Refused('Доступ к Cloudflare отклонён. Проверьте полномочия токена.')
            if response.status == 429:
                raise Refused('Запрос отклонён из-за лимита Cloudflare. Повторите позднее.')
            check(response.status == 200)
            check(response.getheader('Content-Type', '').split(';')[0].strip().lower() == 'application/json')
            check(response.getheader('Content-Encoding', 'identity').lower() == 'identity')
            size = response.getheader('Content-Length')
            if size is not None:
                check(re.fullmatch(r'[0-9]{1,8}', size) and 0 < int(size) <= LIMIT)
            raw = response.read(LIMIT + 1)
            check(0 < len(raw) <= LIMIT and (size is None or len(raw) == int(size)))
            return raw
    finally:
        connection.close()


def query(sql, params, columns, maximum):
    path, token = credentials()
    request = dict(durable_object_name='messenger-v1', jurisdiction='none',
                   queries=[dict(sql=sql, params=params)])
    data = json.dumps(request, ensure_ascii=False, separators=(',', ':')).encode()
    raw = post(path, token, data)
    obj = json.loads(raw.decode('utf-8'), object_pairs_hook=unique, parse_constant=invalid_number)
    check(type(obj) is dict and obj.get('success') is True and obj.get('errors', []) == [])
    result = obj['result']
    check(type(result) is dict and 'error' not in result and isinstance(result['results'], list)
          and len(result['results']) == 1)
    page = result['results'][0]
    check(type(page) is dict and isinstance(page['rows'], list) and len(page['rows']) <= maximum)
    check(page['columns'] == columns or (not page['rows'] and page['columns'] == []))
    rows = []
    for values in page['rows']:
        check(isinstance(values, list) and len(values) == len(columns))
        check(all(token not in value for value in values if isinstance(value, str)))
        row = dict(zip(columns, values))
        check(isinstance(row['id'], str) and re.fullmatch(TICKET, row['id']))
        if 'language' in row:
            check(row['language'] in ('ru', 'en', 'uz') and type(row['created']) is int
                  and type(row['expires']) is int and 0 < row['created'] < row['expires'] < 10**12)
        if 'question' in row:
            check(isinstance(row['question'], str) and 0 < len(row['question']) <= 1200)
            check(row['reply'] is None or (isinstance(row['reply'], str) and 0 < len(row['reply']) <= 2000))
        rows.append(row)
    return rows


def pending(limit, after):
    sql = 'SELECT id,language,created,expires FROM tickets WHERE reply IS NULL AND expires > unixepoch()'
    params = []
    if after is not None:
        cursor = re.fullmatch(r'([1-9][0-9]{0,11})\.(' + TICKET + ')', after)
        if not cursor:
            raise Refused('Используйте значение next из предыдущей страницы.')
        sql += ' AND (created,id) > (?,?)'
        params.extend([int(cursor[1]), cursor[2]])
    sql += ' ORDER BY created,id LIMIT ?'
    rows = query(sql, params + [limit + 1], LIST_COLUMNS, limit + 1)
    keys = [(row['created'], row['id']) for row in rows]
    check(keys == sorted(set(keys)))
    cursor = None
    if len(rows) > limit:
        last = rows[limit - 1]
        cursor = str(last['created']) + '.' + last['id']
    return dict(tickets=rows[:limit], next=cursor)


def show(ticket):
    rows = query('SELECT id,language,created,expires,question,reply FROM tickets '
                 'WHERE id=? AND expires > unixepoch()', [ticket], SHOW_COLUMNS, 1)
    if not rows:
        raise Refused('Действующее обращение с таким ID не найдено.')
    check(rows[0]['id'] == ticket)
    return rows[0]


def unsafe(char):
    return unicodedata.category(char) in ('Cc', 'Cf', 'Cs', 'Zl', 'Zp')


def reply(ticket, stream):
    # The shell may supply one terminating newline. Read no unbounded input.
    try:
        value = stream.read(8002).decode('utf-8').removesuffix('\n')
    except UnicodeDecodeError:
        raise Refused('Нужен текст UTF-8 до 2000 знаков.') from None
    if not value.strip() or len(value) > 2000 or any(c != '\n' and unsafe(c) for c in value):
        raise Refused('Введите 1–2000 знаков без управляющих символов. Переносы строк LF разрешены.')
    if credentials()[1] in value:
        raise Refused('Ответ содержит служебные данные.')
    # One conditional statement. No race between inspecting and saving a reply.
    rows = query('UPDATE tickets SET reply=? WHERE id=? AND reply IS NULL AND expires > unixepoch() '
                 'RETURNING id', [value, ticket], ['id'], 1)
    if not rows:
        raise Refused('Ответ не записан. Обращение уже обработано, удалено или срок истёк.')
    check(rows == [{'id': ticket}])
    return dict(id=ticket, saved=True)


def display(obj):
    # Preserve readable Unicode, escape ANSI, directional overrides and line separators.
    raw = json.dumps(obj, ensure_ascii=False, indent=2)
    return ''.join(json.dumps(char, ensure_ascii=True)[1:-1]
                   if char != '\n' and unsafe(char) else char for char in raw)


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.exit(2, 'Проверьте команду и параметры через --help. Для записи ответа необходим --confirm.\n')


def main(argv=None, stream=None):
    cli = Parser(description=__doc__, allow_abbrev=False)
    commands = cli.add_subparsers(dest='operation', required=True)
    inbox = commands.add_parser('list', help='Очередь без ответов, начиная с самых ранних.', allow_abbrev=False)
    inbox.add_argument('--limit', type=int, default=20, help='От 1 до 100, по умолчанию 20.')
    inbox.add_argument('--after', help='Значение next из предыдущей страницы.')
    for command, label in [('show', 'Прочитать обращение.'), ('reply', 'Сохранить один ответ из stdin.')]:
        op = commands.add_parser(command, help=label, allow_abbrev=False)
        op.add_argument('id', help='24 строчных шестнадцатеричных символа.')
        if command == 'reply':
            op.add_argument('--confirm', action='store_true', required=True, help='Подтвердить отправку ответа.')
    args = cli.parse_args(argv)
    try:
        if args.operation == 'list':
            if not 1 <= args.limit <= 100:
                raise Refused('Выберите размер страницы от 1 до 100.')
            obj = pending(args.limit, args.after)
        else:
            if not re.fullmatch(TICKET, args.id):
                raise Refused('Неверный ID обращения.')
            obj = show(args.id) if args.operation == 'show' else reply(
                args.id, sys.stdin.buffer if stream is None else stream)
        print(display(obj))
        return 0
    except Refused as exc:
        print(str(exc), file=sys.stderr)
    except (OSError, ValueError, TypeError, AttributeError, KeyError, IndexError, RecursionError, http.client.HTTPException):
        message = 'Не удалось подтвердить результат запроса.'
        if args.operation == 'reply':
            message += ' Проверьте состояние через show перед повтором.'
        print(message, file=sys.stderr)
    return 1


if __name__ == '__main__':
    raise SystemExit(main())
