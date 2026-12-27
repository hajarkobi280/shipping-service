"""Check the isolated Compose demo. Only the Python standard library is needed."""
import json
import os
import uuid
from urllib.error import HTTPError
from urllib.request import Request, urlopen

BASE = f"http://127.0.0.1:{int(os.environ.get('DEMO_SHIPPING_PORT', 18086))}"
SHIPMENTS = "/api/shipments"


def request(method, path, status, body=None, auth=False):
    headers = {"Content-Type": "application/json"}
    if auth:
        headers["Authorization"] = "Bearer demo"
    data = json.dumps(body).encode() if body is not None else None
    try:
        response = urlopen(Request(BASE + path, data=data, headers=headers, method=method), timeout=15)
    except HTTPError as error:
        response = error
    with response:
        if response.status != status:
            raise RuntimeError(f"{method} {path} returned {response.status}, expected {status}")
        print(method, path, status)
        if status < 400:
            return json.load(response)


def main():
    request("GET", "/health/ready", 200)
    request("GET", SHIPMENTS, 401)
    request("GET", SHIPMENTS, 200, auth=True)
    order = "demo-" + str(uuid.uuid4().int)
    address = {"name": "Client Démo", "address": "10 rue Test", "city": "Casablanca"}
    request("POST", SHIPMENTS, 409, {"orderId": "unpaid", "address": address})
    payload = {"orderId": order, "address": address}
    shipment = request("POST", SHIPMENTS, 201, payload)
    if shipment["status"] != "PREPARING" or request("POST", SHIPMENTS, 200, payload)["id"] != shipment["id"]:
        raise RuntimeError("The duplicate request must return the same shipment")
    path = f"{SHIPMENTS}/{shipment['id']}/status"
    request("PATCH", path, 409, {"status": "DELIVERED"})
    for state in ("SHIPPED", "IN_TRANSIT", "DELIVERED"):
        request("PATCH", path, 200, {"status": state})
    result = request("GET", f"{SHIPMENTS}/order/{order}", 200)
    if result["status"] != "DELIVERED" or result["id"] != shipment["id"]:
        raise RuntimeError("Unexpected final shipment")
    print("OK: one shipment for a paid order, delivered")


if __name__ == "__main__":
    main()
