# Logistics Train Loader
#
# inputs:  green: wagon requests (negative)
#            red: chest contents
#
# outputs: green: chest requests and R=1 while requesting
#            red: L=1 to enable inserters/loaders
#
# The requester chest sets its requests from the green wire. Clearing them
# when the chest is full stops the robots, so the loader can empty it.
# (R=1 is there for a chest enabled by the circuit condition R = 1.)

def await_requests(reqs):
    # Send all requests to green
    output.green = {sig: -v for sig, v in reqs}
    print(f"Requesting {output.green}")
    output.green.R = 1

    # Wait until the chest holds at least each requested amount
    for sig, v in reqs:
        wait_gt(sig, -v - 1, input.red)

    # Clear the requests so no more items arrive
    clear(output.green)
    print("All requests fulfilled")

def load_requests():
    # Turn on the loader until the chest is empty
    output.red.L = 1
    wait_empty(input.red)
    output.red.L = 0

while True:
    clear(output)
    wait_neq(ANY_SIGNAL, 0, input.green)
    # Requests can arrive over a few ticks: give the rest a moment
    wait(2)
    reqs = list(input.green)
    await_requests(reqs)
    load_requests()
    # Wait for the train to leave before serving the next one
    wait_empty(input.green)
