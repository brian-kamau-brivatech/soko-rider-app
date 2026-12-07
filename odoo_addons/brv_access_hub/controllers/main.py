"""BRV Access Hub: the Access Timeout Controller's Remote Instances, for BRV Cloud.

Only BRV Cloud calls these (server to server) with the header X-BRV-Hub-Key; the BRV Licence app
never sees this address or key. Each call answers {'ok': True, ...} or {'ok': False, 'error': '...'}.

  /brv_access_hub/instances  {refresh}                  list; refresh asks every instance for its real state
  /brv_access_hub/check      {id}                       ask one instance for its real state
  /brv_access_hub/add        {name, url, api_key}       add a client system (then checks it answers to the key)
  /brv_access_hub/remove     {id}                       take a system off the list (does not unlock it)
  /brv_access_hub/switch     {id, on: true}             system ON: lock removed, any planned switch-off cancelled
                             {id, on: false, reason,    system OFF now (reason shown on the lock page)
                              message}
                             {id, on: false, reason,    system goes OFF at off_at (UTC ISO); users see a daily
                              off_at, reminder_days}    reminder popup from reminder_days before; until then it works

How the client module decides (access_timeout_client): restriction on + no end date = blocked now;
restriction on + end date in the future = works until then (reminder popup), blocked after.
"""
import hmac
import logging
from datetime import datetime, timedelta, timezone

from odoo import fields, http
from odoo.exceptions import UserError
from odoo.http import request

_logger = logging.getLogger(__name__)

NAIROBI = timezone(timedelta(hours=3), 'EAT')
SET = '/access_timeout/remote/set'
STATUS = '/access_timeout/remote/status'


def _authorised():
    key = request.env['ir.config_parameter'].sudo().get_param('brv_access_hub.key') or ''
    got = request.httprequest.headers.get('X-BRV-Hub-Key') or ''
    return bool(key and got and hmac.compare_digest(key, got))


def _utc_naive(value):
    """'2026-12-31T21:00:00Z' / '...+03:00' / '2026-12-31 21:00:00' -> naive UTC datetime (Odoo's storage)."""
    s = str(value).strip().replace('Z', '+00:00')
    d = datetime.fromisoformat(s)
    if d.tzinfo:
        d = d.astimezone(timezone.utc).replace(tzinfo=None)
    return d.replace(microsecond=0)


def _local(utc_naive):
    """Naive UTC -> 'YYYY-MM-DD HH:MM' in Nairobi time, for the status line."""
    return utc_naive.replace(tzinfo=timezone.utc).astimezone(NAIROBI).strftime('%Y-%m-%d %H:%M')


def _out(r):
    return {
        'id': r.id,
        'name': r.name,
        'url': r.base_url or '',
        'status': r.last_status or 'unknown',     # unknown | unlocked | locked | error
        'on': r.last_status != 'locked',
        'reason': r.last_reason or '',
        'synced': fields.Datetime.to_string(r.last_synced) if r.last_synced else None,
        'error': (r.last_error or '') if r.last_status == 'error' else '',
    }


def _call(rec, path, payload):
    """Call the instance; a refusal (wrong key, error) is recorded on the row and returned as text."""
    try:
        res = rec._call(path, payload)
    except UserError as e:
        rec.write({'last_status': 'error', 'last_error': str(e), 'last_synced': fields.Datetime.now()})
        return None, str(e)
    if isinstance(res, dict) and res.get('ok') is False:
        msg = '%s refused: %s' % (rec.name, res.get('error') or 'unknown error')
        if res.get('error') == 'unauthorized':
            msg += ' (its API key does not match the one saved here)'
        rec.write({'last_status': 'error', 'last_error': msg, 'last_synced': fields.Datetime.now()})
        return None, msg
    return res or {}, ''


def _check(rec):
    info, err = _call(rec, STATUS, {})
    if err:
        return err
    if info.get('blocked'):
        vals = {'last_status': 'locked', 'last_reason': info.get('reason') or False}
    else:
        reason = False
        if info.get('reminder') and info.get('access_end'):
            try:
                when = _local(_utc_naive(info['access_end']))
            except ValueError:
                when = str(info['access_end'])[:16]
            reason = 'Goes off %s%s' % (when, (': ' + info['reason']) if info.get('reason') else '')
        vals = {'last_status': 'unlocked', 'last_reason': reason}
    vals.update(last_synced=fields.Datetime.now(), last_error=False)
    rec.write(vals)
    return ''


class BrvAccessHub(http.Controller):

    def _guard(self):
        if not _authorised():
            _logger.warning('brv_access_hub: refused call from %s', request.httprequest.remote_addr)
            return {'ok': False, 'error': 'unauthorized'}
        return None

    def _rec(self, id):
        return request.env['access.timeout.remote.instance'].sudo().browse(int(id or 0)).exists()

    @http.route('/brv_access_hub/instances', type='json', auth='public', csrf=False, methods=['POST'])
    def instances(self, refresh=False, **kw):
        bad = self._guard()
        if bad:
            return bad
        recs = request.env['access.timeout.remote.instance'].sudo().search([])
        if refresh:
            for r in recs:
                _check(r)
        return {'ok': True, 'instances': [_out(r) for r in recs]}

    @http.route('/brv_access_hub/check', type='json', auth='public', csrf=False, methods=['POST'])
    def check(self, id=0, **kw):
        bad = self._guard()
        if bad:
            return bad
        rec = self._rec(id)
        if not rec:
            return {'ok': False, 'error': 'Instance not found.'}
        err = _check(rec)
        return {'ok': not err, 'error': err, 'instance': _out(rec)}

    @http.route('/brv_access_hub/switch', type='json', auth='public', csrf=False, methods=['POST'])
    def switch(self, id=0, on=None, reason='', message='', off_at=None, reminder_days=3, **kw):
        bad = self._guard()
        if bad:
            return bad
        rec = self._rec(id)
        if not rec:
            return {'ok': False, 'error': 'Instance not found.'}
        if on is None:
            return {'ok': False, 'error': 'Say on or off.'}
        origin = 'BRV Licence app'
        if on:
            # Clear the dates too, so an old planned switch-off cannot come back.
            payload = {'enabled': False, 'access_start': False, 'access_end': False, 'reminder_enabled': False, 'origin': origin}
            vals = {'last_status': 'unlocked', 'last_reason': False}
        else:
            reason = (reason or '').strip()[:200]
            if not reason:
                return {'ok': False, 'error': 'A reason is required to switch a system off.'}
            payload = {'enabled': True, 'reason': reason, 'access_start': False, 'origin': origin}
            if (message or '').strip():
                payload['message'] = message.strip()
            if off_at:
                try:
                    end = _utc_naive(off_at)
                except ValueError:
                    return {'ok': False, 'error': 'Bad date.'}
                if end <= datetime.utcnow():
                    return {'ok': False, 'error': 'The switch-off date must be in the future.'}
                days = max(0, int(reminder_days or 0))
                payload.update(access_end=fields.Datetime.to_string(end), show_countdown=False,
                               reminder_enabled=days > 0, reminder_days_before=days)
                vals = {'last_status': 'unlocked',
                        'last_reason': 'Goes off %s: %s' % (_local(end), reason)}
            else:
                payload.update(access_end=False, show_countdown=False, reminder_enabled=False)
                vals = {'last_status': 'locked', 'last_reason': reason}
        _res, err = _call(rec, SET, payload)
        if err:
            return {'ok': False, 'error': err, 'instance': _out(rec)}
        vals.update(last_synced=fields.Datetime.now(), last_error=False)
        rec.write(vals)
        _logger.info('brv_access_hub: %s -> %s', rec.name, 'ON' if on else ('OFF at ' + str(off_at) if off_at else 'OFF'))
        return {'ok': True, 'instance': _out(rec)}

    @http.route('/brv_access_hub/add', type='json', auth='public', csrf=False, methods=['POST'])
    def add(self, name='', url='', api_key='', **kw):
        bad = self._guard()
        if bad:
            return bad
        name, url, api_key = (name or '').strip(), (url or '').strip().rstrip('/'), (api_key or '').strip()
        if not name or not url or not api_key:
            return {'ok': False, 'error': 'Name, web address and API key are all needed.'}
        if not url.startswith(('http://', 'https://')):
            url = 'https://' + url
        Inst = request.env['access.timeout.remote.instance'].sudo()
        if Inst.search_count([('base_url', '=ilike', url)]):
            return {'ok': False, 'error': 'That web address is already on the list.'}
        rec = Inst.create({'name': name[:80], 'base_url': url, 'api_key': api_key,
                           'notes': 'Added from the BRV Licence app'})
        err = _check(rec)  # proves the address and the key work
        _logger.info('brv_access_hub: added %s (%s)%s', rec.name, url, ' - ' + err if err else '')
        return {'ok': True, 'warning': err, 'instance': _out(rec)}

    @http.route('/brv_access_hub/remove', type='json', auth='public', csrf=False, methods=['POST'])
    def remove(self, id=0, **kw):
        bad = self._guard()
        if bad:
            return bad
        rec = self._rec(id)
        if not rec:
            return {'ok': False, 'error': 'Instance not found.'}
        if rec.last_status == 'locked':
            return {'ok': False, 'error': 'Switch it ON first, then remove it (otherwise it stays locked).'}
        _logger.info('brv_access_hub: removed %s', rec.name)
        rec.unlink()
        return {'ok': True}
