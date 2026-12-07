import json
import os

from google.cloud import pubsub_v1


def report(message):
    event = json.loads(message.data)
    print(f"FORBIDDEN REQUEST message_id={message.message_id} {json.dumps(event)}", flush=True)
    message.ack()


if __name__ == "__main__":
    subscription = os.environ["SUBSCRIPTION"]
    with pubsub_v1.SubscriberClient() as subscriber:
        stream = subscriber.subscribe(subscription, callback=report)
        print(f"Listening on {subscription}", flush=True)
        stream.result()
