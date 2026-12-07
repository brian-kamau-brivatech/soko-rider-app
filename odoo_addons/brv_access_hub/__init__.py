import secrets

from . import controllers


def post_init_hook(env):
    """A secret key for BRV Cloud, made once. Read it on the server:
    select value from ir_config_parameter where key='brv_access_hub.key'"""
    icp = env['ir.config_parameter'].sudo()
    if not icp.get_param('brv_access_hub.key'):
        icp.set_param('brv_access_hub.key', 'HUB-' + secrets.token_urlsafe(32))
