/* eslint-disable max-len */

// --- Imports ---
const {onDocumentCreated, onDocumentUpdated} =
  require("firebase-functions/v2/firestore");
const {onCall, onRequest, HttpsError} =
  require("firebase-functions/v2/https");
const {defineSecret} = require("firebase-functions/params");

const {initializeApp} = require("firebase-admin/app");
const {getFirestore, FieldValue} = require("firebase-admin/firestore");
const {getMessaging} = require("firebase-admin/messaging");
const stripe = require("stripe");

initializeApp();
const db = getFirestore();

// ====================== SECRETS ======================
const stripeTestKey = defineSecret("STRIPE_SECRET_TEST_KEY");
const stripeLiveKey = defineSecret("STRIPE_SECRET_LIVE_KEY");
const webhookTestKey = defineSecret("STRIPE_WEBHOOK_TEST_KEY");
const webhookLiveKey = defineSecret("STRIPE_WEBHOOK_LIVE_KEY");

// ====================== TEST USERS ======================
// Add your UID and any tester UIDs here
const TEST_USERS = [
  "3K8HpLykeOgfcd9LLZM2fizWyNq2",
  "3thmMojTt4brj6JcxrrihVblA6n2",
  "jgitF3Wn9zZa8Kue1nVItjkd7dg2",
  "eEngUxN6W1Ua1Zwo3hdoiBIm6qz2",
  // "another-tester-uid-2",
];

// ====================== HELPERS ======================
const isTestUser = (userId) => TEST_USERS.includes(userId || "");

const getStripeClient = (userId) => {
  const useTest = isTestUser(userId);
  const key = useTest ? stripeTestKey.value() : stripeLiveKey.value();

  console.log(`🔑 Stripe Mode for user ${userId}: ${useTest ? "TEST" : "LIVE"}`);
  return stripe(key);
};


// =============================================================================
// FUNCTION 1: NOTIFY DRIVERS OF NEW RIDES
// =============================================================================
exports.notifyDriversOfNewRide = onDocumentCreated("rideRequests/{rideId}",
    (event) => {
      const snapshot = event.data;
      if (!snapshot) {
        console.log("No data associated with the event");
        return;
      }
      const rideRequest = snapshot.data();
      const rideId = event.params.rideId;

      const logMessage =
        `New ride request: ${rideId}. ` +
        `Pickup: ${rideRequest.pickupAddress || "Unknown"}`;
      console.log(logMessage);

      const message = {
        topic: "online_drivers",
        android: {
          notification: {sound: "ridenotification"},
          priority: "high",
        },
        apns: {
          headers: {
            "apns-push-type": "alert",
            "apns-priority": "10",
          },
          payload: {
            aps: {
              alert: {
                title: "New Ride Request!",
                body: `Pickup from: ${rideRequest.pickupAddress || "Unknown"}`,
              },
              sound: "ridenotification.wav",
            },
          },
        },
        data: {
          click_action: "FLUTTER_NOTIFICATION_CLICK",
          rideId: rideId,
          type: "ride_request",
          title: "New Ride Request!",
          body: `Pickup from: ${rideRequest.pickupAddress || "Unknown"}`,
        },
      };

      return getMessaging().send(message)
          .then((response) => console.log("Notification sent successfully"))
          .catch((error) => console.error("Notification error:", error));
    });

// =============================================================================
// FUNCTION 2: NOTIFY ON NEW CHAT MESSAGE
// =============================================================================
exports.notifyOnNewChatMessage = onDocumentCreated(
    "chats/{rideId}/messages/{messageId}",
    async (event) => {
      const snapshot = event.data;
      if (!snapshot) return;

      const msg = snapshot.data();
      const receiverId = msg.receiverId;
      if (!receiverId) return;

      const senderName = msg.senderName || "Your driver/passenger";
      const text = msg.text || "New message";

      const message = {
        topic: `user_${receiverId}`,
        notification: {
          title: senderName,
          body: text.length > 100 ? text.substring(0, 97) + "..." : text,
        },
        android: {
          priority: "high",
          notification: {
            channelId: "default_channel",
            sound: "default",
            priority: "high",
          },
        },
        apns: {
          payload: {aps: {sound: "default"}},
        },
        data: {
          click_action: "FLUTTER_NOTIFICATION_CLICK",
          type: "chat",
          rideId: event.params.rideId,
        },
      };

      try {
        await getMessaging().send(message);
        console.log("Chat notification sent");
      } catch (error) {
        console.error("Chat notification error:", error);
      }
    });

// =============================================================================
// FUNCTION 3: NOTIFY PASSENGER OF RIDE STATUS CHANGES
// =============================================================================
exports.notifyPassengerOfRideStatusChange = onDocumentUpdated(
    "rideRequests/{rideId}",
    async (event) => {
      const before = event.data.before.data();
      const after = event.data.after.data();

      if (before.status === after.status) return;

      const passengerId = after.passengerId;
      if (!passengerId) return;

      let title; let body;
      switch (after.status) {
        case "accepted":
          title = "Driver Found!";
          body = "Your driver is on the way to pick you up.";
          break;
        case "enroute":
          title = "Driver Arriving!";
          body = "Your driver is at your pickup location.";
          break;
        case "ongoing":
          title = "Trip Started";
          body = `Your trip to ${after.destinationAddress} has begun.`;
          break;
        case "completed":
          title = "Trip Completed";
          body = "You have arrived. Thanks for riding with LeisureRyde!";
          break;
        case "cancelled_by_driver":
        case "cancelled":
          title = "Ride Cancelled";
          body = after.status === "cancelled_by_driver" ?
          "Your driver has cancelled the ride." :
          "Your ride has been cancelled.";
          break;
        default:
          return;
      }

      const message = {
        topic: `user_${passengerId}`,
        notification: {title, body},
        android: {
          priority: "high",
          notification: {
            channelId: "default_channel",
            sound: "default",
            priority: "high",
          },
        },
        apns: {
          headers: {
            "apns-push-type": "alert",
            "apns-priority": "10",
          },
          payload: {
            aps: {alert: {title, body}, sound: "default"},
          },
        },
        data: {
          click_action: "FLUTTER_NOTIFICATION_CLICK",
          type: "ride_status",
          rideId: event.params.rideId,
          status: after.status,
        },
      };

      try {
        await getMessaging().send(message);
        console.log(`Passenger notified — status: ${after.status}`);
      } catch (error) {
        console.error("Passenger notification error:", error);
      }
    });

// =============================================================================
// FUNCTION 3B: NOTIFY DRIVER WHEN A TIP SUCCEEDS
// =============================================================================
exports.notifyDriverOfTip = onDocumentUpdated(
    "rideRequests/{rideId}",
    async (event) => {
      if (!event.data || !event.data.before || !event.data.after) return;
      const before = event.data.before.data();
      const after = event.data.after.data();

      // Fire only on the transition to a successful tip, so both chargeRideTip
      // and the Stripe webhook path notify once (never on unrelated updates).
      if (before.tipStatus === "succeeded" || after.tipStatus !== "succeeded") {
        return;
      }

      const driverId = after.driverId;
      if (!driverId) return;

      const amount = Number(after.tipAmount) || 0;
      const from = after.passengerName ? ` from ${after.passengerName}` : "";
      const title = "You received a tip!";
      const body = amount > 0 ?
        `$${amount.toFixed(2)} tip${from} — 100% goes to you.` :
        `You received a tip${from} — 100% goes to you.`;

      const message = {
        topic: `user_${driverId}`,
        notification: {title, body},
        android: {
          priority: "high",
          notification: {
            channelId: "default_channel",
            sound: "default",
            priority: "high",
          },
        },
        apns: {
          headers: {
            "apns-push-type": "alert",
            "apns-priority": "10",
          },
          payload: {
            aps: {alert: {title, body}, sound: "default"},
          },
        },
        data: {
          click_action: "FLUTTER_NOTIFICATION_CLICK",
          type: "tip",
          rideId: event.params.rideId,
          amount: amount.toString(),
        },
      };

      try {
        await getMessaging().send(message);
        console.log(`Driver ${driverId} notified of tip on ride ${event.params.rideId}`);
      } catch (error) {
        console.error("Driver tip notification error:", error);
      }
    });

const getOrCreateStripeCustomer = async (stripeClient, userId) => {
  const userRef = db.collection("users").doc(userId);
  const userSnap = await userRef.get();
  const userData = userSnap.exists ? userSnap.data() : {};
  const existingId = userData.stripeCustomerId;
  if (existingId) {
    try {
      await stripeClient.customers.retrieve(existingId);
      return existingId;
    } catch (e) {
      console.warn(`Stored Stripe customer ${existingId} invalid for ${userId}, recreating.`);
    }
  }

  const customer = await stripeClient.customers.create({
    metadata: {firebase_user_id: userId},
    email: userData.email || undefined,
    name: [userData.firstName, userData.lastName].filter(Boolean).join(" ") || undefined,
  });
  await userRef.set({stripeCustomerId: customer.id}, {merge: true});
  return customer.id;
};

// =============================================================================
// FUNCTION 5: CREATE STRIPE CHECKOUT SESSION (Per User Decision)
// =============================================================================
exports.createStripeCheckout = onCall(
    {secrets: [stripeTestKey, stripeLiveKey]},
    async (request) => {
      if (!request.auth) {
        throw new HttpsError(
            "unauthenticated",
            "You must be logged in to make a payment.",
        );
      }

      const userId = request.auth.uid;
      const {amount, currency, bookingId} = request.data || {};

      if (!amount || !currency || !bookingId) {
        throw new HttpsError(
            "invalid-argument",
            "Missing required payment data.",
        );
      }

      const paymentRef = db.collection("payments").doc();
      const paymentId = paymentRef.id;

      try {
        const stripeClient = getStripeClient(userId);
        const customerId = await getOrCreateStripeCustomer(stripeClient, userId);

        const session = await stripeClient.checkout.sessions.create({
          customer: customerId,
          payment_method_types: ["card"],
          mode: "payment",
          line_items: [{
            price_data: {
              currency: currency,
              unit_amount: Math.round(parseFloat(amount) * 100),
              product_data: {name: "Leisure Ryde Service"},
            },
            quantity: 1,
          }],
          // Save the card for future off-session charges (tips) without re-entering details.
          payment_intent_data: {
            setup_future_usage: "off_session",
            metadata: {
              payment_id: paymentId,
              user_id: userId,
              booking_id: bookingId,
              type: "ride_fare",
            },
          },
          success_url: "https://example.com/success",
          cancel_url: "https://example.com/cancel",
          metadata: {
            payment_id: paymentId,
            user_id: userId,
            booking_id: bookingId,
            type: "ride_fare",
          },
        });

        await paymentRef.set({
          userId: userId,
          bookingId: bookingId,
          amount: parseFloat(amount),
          currency: currency,
          status: "pending",
          type: "ride_fare",
          stripeCustomerId: customerId,
          createdAt: FieldValue.serverTimestamp(),
          stripeSessionId: session.id,
        });

        return {checkoutUrl: session.url, paymentId: paymentId};
      } catch (error) {
        console.error("Stripe session creation failed:", error);
        throw new HttpsError("internal", "Could not create a payment session.");
      }
    });

// =============================================================================
// FUNCTION 7: CHARGE A TIP (OFF-SESSION, NO CARD RE-ENTRY)
// =============================================================================
exports.chargeRideTip = onCall(
    {secrets: [stripeTestKey, stripeLiveKey]},
    async (request) => {
      if (!request.auth) {
        throw new HttpsError("unauthenticated", "You must be logged in to tip.");
      }
      const userId = request.auth.uid;
      const {rideId, tipAmount} = request.data || {};
      const amount = parseFloat(tipAmount);
      if (!rideId || !Number.isFinite(amount) || amount <= 0 || amount > 500) {
        throw new HttpsError("invalid-argument", "Invalid tip amount.");
      }

      const rideRef = db.collection("rideRequests").doc(rideId);
      const rideSnap = await rideRef.get();
      if (!rideSnap.exists) throw new HttpsError("not-found", "Ride not found.");
      const ride = rideSnap.data();
      if (ride.userId !== userId) {
        throw new HttpsError("permission-denied", "Not your ride.");
      }
      if (ride.status !== "completed") {
        throw new HttpsError("failed-precondition", "Trip is not completed.");
      }
      if (ride.tipStatus === "succeeded" || (ride.tipAmount && ride.tipAmount > 0 && ride.tipStatus !== "failed")) {
        return {status: "already_tipped"};
      }

      // Find the original ride fare payment for this user/ride.
      let paymentRef = null;
      if (ride.paymentId) {
        const byId = db.collection("payments").doc(ride.paymentId);
        const byIdSnap = await byId.get();
        if (byIdSnap.exists && byIdSnap.data().userId === userId) {
          paymentRef = byId;
        }
      }
      if (!paymentRef) {
        const q = await db.collection("payments")
            .where("bookingId", "==", rideId)
            .where("userId", "==", userId)
            .limit(10)
            .get();
        for (const doc of q.docs) {
          if (doc.data().type !== "tip") {
            paymentRef = doc.ref;
            break;
          }
        }
      }
      if (!paymentRef) {
        throw new HttpsError("failed-precondition", "Original payment not found.");
      }

      const stripeClient = getStripeClient(userId);
      let sourcePayment = (await paymentRef.get()).data();

      // If the webhook was delayed or missed, verify the Checkout Session directly
      // with Stripe and sync the saved card refs before charging the tip.
      if (sourcePayment.status !== "succeeded" && sourcePayment.stripeSessionId) {
        try {
          const session = await stripeClient.checkout.sessions.retrieve(
              sourcePayment.stripeSessionId);
          if (session.payment_status === "paid") {
            const piId = typeof session.payment_intent === "string" ?
              session.payment_intent :
              (session.payment_intent && session.payment_intent.id) || null;
            let customerId = typeof session.customer === "string" ?
              session.customer :
              (session.customer && session.customer.id) ||
              sourcePayment.stripeCustomerId || null;
            let paymentMethodId = null;
            if (piId) {
              const pi = await stripeClient.paymentIntents.retrieve(piId);
              paymentMethodId = typeof pi.payment_method === "string" ?
                pi.payment_method :
                (pi.payment_method && pi.payment_method.id) || null;
              customerId = (typeof pi.customer === "string" ?
                pi.customer : (pi.customer && pi.customer.id)) || customerId;
            }
            await paymentRef.update({
              status: "succeeded",
              stripePaymentIntentId: piId,
              stripeCustomerId: customerId,
              stripePaymentMethodId: paymentMethodId,
              updatedAt: FieldValue.serverTimestamp(),
            });
            sourcePayment = (await paymentRef.get()).data();
            console.log(`Synced paid Checkout Session ${session.id} for payment ${paymentRef.id}`);
          }
        } catch (e) {
          console.error("Failed to verify original Checkout Session:", e);
        }
      }

      if (sourcePayment.status !== "succeeded") {
        throw new HttpsError(
            "failed-precondition",
            "Original payment not confirmed yet. Please try again in a moment.",
        );
      }

      const customerId = sourcePayment.stripeCustomerId ||
          (await getOrCreateStripeCustomer(stripeClient, userId));
      let paymentMethodId = sourcePayment.stripePaymentMethodId || null;
      if (!paymentMethodId && sourcePayment.stripePaymentIntentId) {
        const pi = await stripeClient.paymentIntents.retrieve(
            sourcePayment.stripePaymentIntentId);
        paymentMethodId = typeof pi.payment_method === "string" ?
          pi.payment_method : (pi.payment_method && pi.payment_method.id) || null;
      }
      if (!paymentMethodId) {
        throw new HttpsError(
            "failed-precondition",
            "No saved card available for tipping. Please add a payment method.",
        );
      }

      // Prevent duplicate charges: reuse existing succeeded/requires_action tip payment for this ride.
      const existingTipQ = await db.collection("payments")
          .where("rideId", "==", rideId)
          .where("userId", "==", userId)
          .where("type", "==", "tip")
          .where("status", "in", ["succeeded", "requires_action"])
          .limit(1)
          .get();
      if (!existingTipQ.empty) {
        const existing = existingTipQ.docs[0].data();
        if (existing.status === "succeeded") return {status: "already_tipped", paymentId: existingTipQ.docs[0].id};
        return {status: existing.status, paymentId: existingTipQ.docs[0].id};
      }

      const tipPaymentRef = db.collection("payments").doc();
      const tipPaymentId = tipPaymentRef.id;
      const currency = (sourcePayment.currency || "usd").toLowerCase();
      const amountCents = Math.round(amount * 100);

      await tipPaymentRef.set({
        userId,
        rideId,
        bookingId: rideId,
        amount,
        currency,
        status: "pending",
        type: "tip",
        stripeCustomerId: customerId,
        stripePaymentMethodId: paymentMethodId,
        createdAt: FieldValue.serverTimestamp(),
      });
      await rideRef.update({tipStatus: "pending", tipPaymentId, updatedAt: FieldValue.serverTimestamp()});

      try {
        const paymentIntent = await stripeClient.paymentIntents.create({
          amount: amountCents,
          currency,
          customer: customerId,
          payment_method: paymentMethodId,
          off_session: true,
          confirm: true,
          description: `Tip for Leisure Ryde trip ${rideId}`,
          metadata: {
            payment_id: tipPaymentId,
            user_id: userId,
            ride_id: rideId,
            type: "tip",
          },
        }, {idempotencyKey: `tip_${rideId}_${amountCents}`});

        await tipPaymentRef.update({
          stripePaymentIntentId: paymentIntent.id,
          status: paymentIntent.status === "succeeded" ? "succeeded" : paymentIntent.status,
          updatedAt: FieldValue.serverTimestamp(),
        });

        if (paymentIntent.status === "succeeded") {
          await rideRef.update({
            tipAmount: amount,
            tipStatus: "succeeded",
            tipPaymentId,
            tippedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
          });
          return {status: "succeeded", paymentId: tipPaymentId};
        }

        // Requires action (SCA) ? client would need to handle; report clearly.
        if (paymentIntent.status === "requires_action" || paymentIntent.status === "requires_payment_method") {
          await tipPaymentRef.update({status: "requires_action", clientSecret: paymentIntent.client_secret || null});
          await rideRef.update({tipStatus: "requires_action", updatedAt: FieldValue.serverTimestamp()});
          return {status: "requires_action"};
        }

        return {status: paymentIntent.status};
      } catch (error) {
        console.error("chargeRideTip failed:", error);
        await tipPaymentRef.update({
          status: "failed",
          error: error.message || "Tip charge failed",
          updatedAt: FieldValue.serverTimestamp(),
        });
        await rideRef.update({tipStatus: "failed", updatedAt: FieldValue.serverTimestamp()});
        if (error.code === "authentication_required") {
          throw new HttpsError("failed-precondition", "Card requires authentication. Tip could not be completed automatically.");
        }
        throw new HttpsError("internal", error.message || "Could not charge tip.");
      }
    });

// =============================================================================
// FUNCTION 6: STRIPE WEBHOOK LISTENER (Works for both Test & Live)
// =============================================================================
exports.stripeWebhook = onRequest(
    {secrets: [stripeTestKey, stripeLiveKey, webhookTestKey, webhookLiveKey]},
    async (req, res) => {
      const sig = req.headers["stripe-signature"];

      // Use the appropriate webhook secret based on current preference
      const stripeClient = stripe(stripeTestKey.value());

      let event;

      try {
        event = stripeClient.webhooks.constructEvent(
            req.rawBody, sig, webhookLiveKey.value(), // try live secret first
        );
      } catch (liveErr) {
        try {
          event = stripeClient.webhooks.constructEvent(
              req.rawBody, sig, webhookTestKey.value(), // fall back to test
          );
        } catch (testErr) {
          // both failed ??" genuinely invalid signature
          res.status(400).send(`Webhook Error: ${testErr.message}`);
          return;
        }
      }

      const handleSucceededPayment = async (paymentId, modeStripeClient) => {
        if (!paymentId) return;
        const paymentRef = db.collection("payments").doc(paymentId);
        const paymentSnap = await paymentRef.get();
        if (!paymentSnap.exists) return;
        const payment = paymentSnap.data();
        const paymentIntentId = payment.stripePaymentIntentId;
        let paymentMethodId = null;
        let customerId = payment.stripeCustomerId || null;
        if (paymentIntentId) {
          try {
            const pi = await modeStripeClient.paymentIntents.retrieve(paymentIntentId);
            paymentMethodId = typeof pi.payment_method === "string" ? pi.payment_method : (pi.payment_method && pi.payment_method.id) || null;
            customerId = (typeof pi.customer === "string" ? pi.customer : (pi.customer && pi.customer.id)) || customerId;
          } catch (e) {
            console.error(`Failed to retrieve payment intent ${paymentIntentId}:`, e);
          }
        }
        await paymentRef.update({
          status: "succeeded",
          updatedAt: FieldValue.serverTimestamp(),
          stripePaymentMethodId: paymentMethodId,
          stripeCustomerId: customerId,
        });
        if (payment.type === "tip" && payment.rideId) {
          await db.collection("rideRequests").doc(payment.rideId).update({
            tipAmount: payment.amount,
            tipStatus: "succeeded",
            tipPaymentId: paymentId,
            tippedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
      };

      try {
        if (event.type === "checkout.session.completed") {
          const session = event.data.object;
          const paymentId = session.metadata && session.metadata.payment_id;
          await db.collection("payments").doc(paymentId).update({
            status: "succeeded",
            updatedAt: FieldValue.serverTimestamp(),
            stripePaymentIntentId: session.payment_intent,
            stripeCustomerId: session.customer || null,
          });
          const modeClient = event.livemode ? stripe(stripeLiveKey.value()) : stripe(stripeTestKey.value());
          await handleSucceededPayment(paymentId, modeClient);
          console.log(`Updated payment ${paymentId} to 'succeeded'.`);
        } else if (event.type === "payment_intent.succeeded") {
          const pi = event.data.object;
          const paymentId = pi.metadata && pi.metadata.payment_id;
          if (paymentId) {
            await db.collection("payments").doc(paymentId).update({
              status: "succeeded",
              updatedAt: FieldValue.serverTimestamp(),
              stripePaymentIntentId: pi.id,
              stripeCustomerId: typeof pi.customer === "string" ? pi.customer : (pi.customer && pi.customer.id) || null,
              stripePaymentMethodId: typeof pi.payment_method === "string" ? pi.payment_method : (pi.payment_method && pi.payment_method.id) || null,
            });
            if (pi.metadata && pi.metadata.type === "tip" && pi.metadata.ride_id) {
              await db.collection("rideRequests").doc(pi.metadata.ride_id).update({
                tipAmount: (pi.amount_received || pi.amount || 0) / 100,
                tipStatus: "succeeded",
                tipPaymentId: paymentId,
                tippedAt: FieldValue.serverTimestamp(),
                updatedAt: FieldValue.serverTimestamp(),
              });
            }
          }
        } else if (event.type === "payment_intent.payment_failed") {
          const pi = event.data.object;
          const paymentId = pi.metadata && pi.metadata.payment_id;
          if (paymentId) {
            await db.collection("payments").doc(paymentId).update({
              status: "failed",
              updatedAt: FieldValue.serverTimestamp(),
              error: (pi.last_payment_error && pi.last_payment_error.message) || "Payment failed",
            });
            if (pi.metadata && pi.metadata.type === "tip" && pi.metadata.ride_id) {
              await db.collection("rideRequests").doc(pi.metadata.ride_id).update({
                tipStatus: "failed",
                updatedAt: FieldValue.serverTimestamp(),
              });
            }
          }
        }
      } catch (e) {
        console.error("stripeWebhook handler error:", e);
      }

      res.json({received: true});
    });
