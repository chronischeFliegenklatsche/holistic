from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Response

from ..accounts import invites, provision, users
from ..auth.deps import csrf_guard, require_permission

# User administration is the holistic dashboard's own declared right (permissions manifest
# setup/holistic.json → hp_holistic_users). require_permission is additive: an admin always
# passes, and a non-admin passes only if the central rights administration granted the backing
# group — so this surface is admin-delegatable instead of hard-wired to isAdmin. On a host
# without the group granted to anyone it reduces to admin-only, the prior behaviour.
require_users = require_permission("hp_holistic_users")

router = APIRouter(prefix="/api/admin", tags=["admin"], dependencies=[Depends(require_users)])


@router.get("/users")
def list_users():
    return users.list_users()


@router.delete("/users/{username}", status_code=204, dependencies=[Depends(csrf_guard)])
def delete_user(username: str, purge: bool = False, admin: dict = Depends(require_users)):
    if username == admin["username"]:
        raise HTTPException(400, "You cannot delete your own account")
    try:
        provision.delete_user(username, purge=purge)
    except provision.ProvisionError:
        raise HTTPException(500, "Could not delete the account")
    return Response(status_code=204)


@router.get("/invites")
def list_invites():
    return invites.list_invites()
