# Manual test checklist

Use this list to test a release by hand, on your own machine, with a real Telegram client. It covers milestones 1 to 3, which is version 1.2.0 of `kitty-backend` and `kitty-telegram-bot`. Nothing here touches a server.

It doesn't replace the [smoke checklist](smoke-checklist.md). That one is short, tests the `develop` images, and runs for the first time before going to production.

## How to use it

- **Start a run.** Copy this file into a new issue in this repo, so that you can tick the boxes. This file stays a clean template.
- **Go in order.** The list is one story that starts with an empty database. Each section uses the data from the sections before it, and the balances only match if you follow the order.
- **Short run.** Do only the items marked **[core]**. The other items change nothing that a later [core] item needs.
- **One command at a time.** Wait for the reply before you send the next command. After `/account new`, wait about 5 seconds more. Telegram gives send times in whole seconds, and Kitty treats a payment from before an Account opened as part of its opening balance. So a command that is too fast doesn't change the balance.
- **When a check fails,** write a short note under the item: what you sent, what came back, and the time. Then continue. Stop only if the next items can't work without it.
- **This repo is public.** Never put a Telegram id, a token, a join link, or a screenshot with a real name in the issue. Use invented names for Placeholder Members.

## Names in this list

| Name | Meaning |
|---|---|
| **Ana** | Your first Telegram account. Where a reply says "Ana", you see that account's Telegram first name. |
| **Ben** | The second Telegram account. It can be yours or another person's. Its first name must differ from Ana's. |
| `@BOT` | The username of the test bot. In a group chat, always type it, as in `/group@BOT`. |
| **Private chat** | The chat between one person and the bot. |

"Today" is the current date, written like `20 Nov 2026`.

## S. Setup

Run each command from the root of this repo.

- [ ] **S1 [core]** Start Docker Desktop, and check that your computer's clock is right. In Windows: **Settings > Time & language > Date & time > Sync now**. Kitty compares its own clock with Telegram's, so a wrong clock gives wrong balances.
- [ ] **S2 [core]** Tell the other developer that you will use the shared test bot. Telegram lets only one running copy of a bot read its messages, so two copies disturb each other.
- [ ] **S3 [core]** Copy `local/.env.example` to `local/.env` and fill it in:
  - `TELEGRAM_BOT_TOKEN`: the token of the test bot.
  - `CHANNEL_API_KEY`: any random text of at least 32 characters.
  - `ALLOWED_USERS`: **only Ana's** Telegram id for now. Telegram Desktop shows ids in profiles after you turn on **Settings > Advanced > Experimental settings > Show Peer IDs in Profile**.
  - `BACKEND_VERSION=1.2.0` and `BOT_VERSION=1.2.0`.
- [ ] **S4 [core]** Start with an empty database. The first command deletes the local Kitty database, if you have one.

  ```sh
  docker compose -f local/compose.yaml down -v
  docker compose -f local/compose.yaml pull
  docker compose -f local/compose.yaml up -d --wait
  ```

- [ ] **S5 [core]** Run `docker compose -f local/compose.yaml ps -a`.
  **Expect:** the backend and the bot use images that end in `:1.2.0`. The backend is `healthy`, the bot is running, and `migrate` shows `Exited (0)`.

## U. Sign-up

- [ ] **U1 [core]** Ben, who is not on the list yet, sends `/start` in his private chat with the bot.
  **Expect:** no reply within a minute, not even an error.
- [ ] **U2 [core]** Add Ben's Telegram id to `ALLOWED_USERS`, after a comma. Then run `docker compose -f local/compose.yaml up -d --wait` again.
  **Expect:** the command succeeds. Ben still gets no reply to his old `/start`.
- [ ] **U3 [core]** Ana sends `/start` in her private chat.
  **Expect:** the privacy notice, which starts with "Kitty privacy notice, version 1". The last message has one button, **I agree**. Don't tap it yet.
- [ ] **U4 [core]** Ana sends `/expense 5 groceries` before she signs up.
  **Expect:** the same notice again, with an **I agree** button.
- [ ] **U5 [core]** Ana taps **I agree** under the notice from U4.
  **Expect:** "You're signed up. Welcome to Kitty! Your command wasn't recorded, so please send it again." Don't send it again.
- [ ] **U6** Ana taps **I agree** under the older notice from U3.
  **Expect:** "You're already signed up."
- [ ] **U7 [core]** Ana sends `/start` again.
  **Expect:** "You're already signed up. These commands work:", then `/expense`, `/transfer`, `/income`, `/account`, `/group`, `/member`, and `/timezone`. No privacy notice.
- [ ] **U8** Ana types `/` in the private chat, without sending it.
  **Expect:** the menu shows the same seven commands.

## A. Accounts

Everything in this section is in Ana's private chat.

- [ ] **A1 [core]** `/account`
  **Expect:** "You have no Accounts yet. Add one with /account new" and nothing about €5, because U4 recorded nothing.
- [ ] **A2 [core]** `/expense 4.50 eating-out`
  **Expect:** "Expense €4.50 for Eating out from Untracked", today, and "From Untracked money. Add your Accounts with /account new."
- [ ] **A3** `/income 2400`
  **Expect:** "Make an Account first with /account new."
- [ ] **A4 [core]** `/account new Cash 100`
  **Expect:** "Cash opens at €100.00. It's your Default Account."
- [ ] **A5 [core]** `/account new Bank 1500`
  **Expect:** "Bank opens at €1,500.00." It says nothing about the Default Account.
- [ ] **A6 [core]** `/account`
  **Expect:** three lines: "Cash €100.00 (default)", "Bank €1,500.00", and "Untracked −€4.50".
- [ ] **A7 [core]** `/account default bank`, then `/account default cash`
  **Expect:** "Bank is now your Default Account.", then "Cash is now your Default Account."

**Close and reopen**

- [ ] **A8 [core]** `/account new Revolut 40`
  **Expect:** "Revolut opens at €40.00."
- [ ] **A9** `/account close revolut`
  **Expect:** "Revolut holds €40.00, and only an Account at zero can be closed. Send /transfer 40 revolut cash first."
- [ ] **A10 [core]** `/transfer 40 revolut cash`
  **Expect:** "Transfer €40.00 from Revolut to Cash", and today.
- [ ] **A11 [core]** `/account close revolut`, then `/account`
  **Expect:** "Revolut is closed." In the list, Cash is at "Cash €140.00 (default)", and the last line is "Closed: Revolut".
- [ ] **A12** `/expense 12 groceries from:revolut`
  **Expect:** "Revolut is closed. Open it again with /account reopen revolut."
- [ ] **A13** `/account new revolut`
  **Expect:** "You already have an Account named Revolut, and it is closed. Open it again with /account reopen revolut."
- [ ] **A14** `/account default revolut`
  **Expect:** "Revolut is closed. Open it again with /account reopen revolut." Cash stays the Default Account.
- [ ] **A15** `/account delete revolut`
  **Expect:** "Revolut has Transactions, so it can't be deleted."
- [ ] **A16 [core]** `/account reopen revolut`
  **Expect:** "Revolut is open again."

**Rename, change, and delete**

- [ ] **A17** `/account new Credit card -320`
  **Expect:** "Credit card opens at −€320.00."
- [ ] **A18** `/account rename credit-card Visa`
  **Expect:** "Credit card is now Visa."
- [ ] **A19** `/account opening visa -300`
  **Expect:** "Visa now opens at −€300.00."
- [ ] **A20** `/account delete visa`, then `/account`
  **Expect:** "Visa is deleted." Visa is not in the list, not even as closed.
- [ ] **A21** `/expense 12 eating-out from:visa`
  **Expect:** a reply that starts with "No Account is named". Nothing is recorded.

**Mistakes**

- [ ] **A22** `/account new bank`
  **Expect:** "You already have an Account named Bank."
- [ ] **A23** `/account new untracked`
  **Expect:** "The name untracked is reserved for Untracked money. Choose another name."
- [ ] **A24** `/account new Savings 1,000`
  **Expect:** "Type thousands without a separator, such as 1000." No Account is added.
- [ ] **A25** `/account delete cash`
  **Expect:** "Cash is your Default Account. Choose another with /account default \<name> first."
- [ ] **A26** `/account default untracked`
  **Expect:** "Untracked money can't be the Default Account."
- [ ] **A27** `/account close untracked`
  **Expect:** "Untracked money can never be closed."

## T. Time zone

Everything in this section is in Ana's private chat.

- [ ] **T1 [core]** `/timezone`
  **Expect:** "Your time zone is Europe/Berlin. The time there is now" and the correct time in Berlin.
- [ ] **T2** `/timezone lisbon`, then `/timezone`
  **Expect:** "Your time zone is now Europe/Lisbon. Only Transactions recorded from now on use it. Earlier Transaction dates don't change." Then the time in Lisbon, one hour behind Berlin.
- [ ] **T3** `/timezone +01:00`
  **Expect:** "UTC offsets don't follow summer time. Send a city, such as /timezone lisbon."
- [ ] **T4** `/timezone san`
  **Expect:** a list of several zones that you could mean. The time zone doesn't change.
- [ ] **T5** `/timezone berlin`
  **Expect:** "Your time zone is now Europe/Berlin."

## R. Record money

Everything in this section is in Ana's private chat. Cash starts at €140.00 and Bank at €1,500.00.

- [ ] **R1 [core]** `/expense 4.50 eat at:Pizza Hut`
  **Expect:** "Expense €4.50 for Eating out at Pizza Hut from Cash", and today. The short word `eat` finds "Eating out".
- [ ] **R2 [core]** `/expense 36,90 groceries at:Lidl from:bank note:weekly shopping`
  **Expect:** "Expense €36.90 for Groceries at Lidl from Bank", today, and "Note: weekly shopping".
- [ ] **R3 [core]** `/income 2400 bank note:salary`
  **Expect:** "Income €2,400.00 into Bank", today, and "Note: salary".
- [ ] **R4 [core]** `/transfer 200 bank cash`
  **Expect:** "Transfer €200.00 from Bank to Cash", and today.
- [ ] **R5 [core]** `/account`
  **Expect:** four lines: "Cash €335.50 (default)", "Bank €3,663.10", "Revolut €0.00", and "Untracked −€4.50".

**Dates**

- [ ] **R6 [core]** `/expense 3 transport on:yesterday`
  **Expect:** "Expense €3.00 for Transport from Cash", with yesterday's date.
- [ ] **R7** `/expense 3 transport on:` with **tomorrow's** day and month and no year, such as `on:31.12` on 30 December.
  **Expect:** a receipt with the last time that day was in the past, such as 31 December of last year. It is never a date in the future.
- [ ] **R8 [core]** `/account`
  **Expect:** the same balances as in R5: "Cash €335.50 (default)" and "Bank €3,663.10". The payments in R6 and R7 happened before Ana added Cash, so they are already part of its opening balance.
- [ ] **R9** `/expense 3 groceries on:today 23:59`
  **Expect:** "is in the future. A date without a time means 12:00."
- [ ] **R10** `/expense 3 groceries on:11/20`
  **Expect:** "The day comes before the month, such as 20.11."

**Mistakes.** Each reply also shows how to type the command, with an example.

- [ ] **R11** `/expense 1,000 groceries`
  **Expect:** "Type thousands without a separator, such as 1000."
- [ ] **R12** `/expense 0 groceries`
  **Expect:** "is not above zero, and the amount must be."
- [ ] **R13** `/expense groceries 12`
  **Expect:** "is not an amount. Type it like 36.90."
- [ ] **R14** `/expense 12`
  **Expect:** "Something is missing from the command."
- [ ] **R15** `/expense 12 lunch`
  **Expect:** a reply that starts with "No Category is named" and lists the closest Categories.
- [ ] **R16** `/expense 12 groceries when:yesterday`
  **Expect:** "is not an option of this command. Its options are at:, by:, from:, split:, in:, on:, and note:."
- [ ] **R17** `/expense 12 groceries from:untracked`
  **Expect:** "Untracked money can't be picked. You can pick Cash, Bank, or Revolut."
- [ ] **R18** `/expense 36.90 groceries split:@ana=20,@ben=50%`
  **Expect:** "A Split can't mix amounts and percentages."
- [ ] **R19** `/income 50 untracked`
  **Expect:** "Income can't go into Untracked money."
- [ ] **R20** `/transfer 10 cash cash`
  **Expect:** "Both names mean the same Account. A Transfer needs two different ones."
- [ ] **R21** Send two commands in one message, on two lines: `/expense 3 groceries` and `/expense 4 groceries`.
  **Expect:** "A command is one line. Send each command as its own message."
- [ ] **R22** Edit the message from R1 and change `4.50` to `5.50`.
  **Expect:** "Editing a sent command changes nothing. Send it again as a new message."
- [ ] **R23** `/account`
  **Expect:** the same balances as in R5: "Cash €335.50 (default)" and "Bank €3,663.10". No mistake recorded anything.

## G. Make a Group from a group chat

- [ ] **G1 [core]** Ana makes a Telegram group named `Flat 3B` with Ben in it. Then she adds the bot to it.
  **Expect:** "Hi, I'm Kitty. To make a Group for this chat, send /start@BOT here. To use a Group you have, send /group link in our private chat."
- [ ] **G2** Ana sends `/group@BOT` in the group chat.
  **Expect:** "This chat has no Group yet. Send /start@BOT to make a new one."
- [ ] **G3** Ben, who hasn't signed up, sends `/start@BOT` in the group chat.
  **Expect:** "You need to sign up before you can use Kitty here." with a **Sign up first** button. No Group is made.
- [ ] **G4 [core]** Ana sends `/start@BOT` in the group chat.
  **Expect:** "Flat 3B is ready. To join it, tap the button." with a **Join** button.
- [ ] **G5 [core]** Ana sends `/group@BOT` in the group chat.
  **Expect:** "Flat 3B", then "Ana (Group owner)", then "Linked chat: Flat 3B".
- [ ] **G6** Ana sends `/start@BOT` in the group chat again.
  **Expect:** "To join Flat 3B, tap the button." with a **Join** button. It doesn't say that a new Group is ready.
- [ ] **G7** Ana types `/` in the group chat, without sending it.
  **Expect:** the menu shows only `/group` and `/member` for this bot.
- [ ] **G8 [core]** Ana sends `/account@BOT` in the group chat.
  **Expect:** "This command works only in our private chat. Nothing was recorded." with an **Open private chat** button. The group chat sees no balance.
- [ ] **G9 [core]** Ana sends `/expense@BOT 20 groceries` in the group chat.
  **Expect:** "Kitty can't record shared Expenses yet."
- [ ] **G10** Ana writes `hello everyone` in the group chat.
  **Expect:** no reply.

## J. Join a Group

- [ ] **J1 [core]** Ben taps **Join** in the group chat, and then **Start** in the private chat that opens.
  **Expect:** the privacy notice, "Kitty privacy notice, version 1", with an **I agree** button. He is not a Member yet.
- [ ] **J2 [core]** Ben taps **I agree**.
  **Expect:** "You're signed up. Welcome to Kitty! You joined Flat 3B as Ben. Change your name there with /member rename me \<name>."
- [ ] **J3 [core]** Look at the group chat, and at Ana's private chat.
  **Expect:** "Ben joined Flat 3B" in the group chat, once, within a few seconds. Nothing in Ana's private chat.
- [ ] **J4** Ben taps **Join** again, and then **Start**.
  **Expect:** "You are already in this Group." See the known differences at the end.
- [ ] **J5** Ana opens `https://t.me/BOT?start=wrongcode` and taps **Start**.
  **Expect:** "This link doesn't work. Ask a Member of the Group for a new one."
- [ ] **J6 [core]** Ben sends `/group@BOT` in the group chat.
  **Expect:** "Ana (Group owner)" and "Ben".

## M. Members

- [ ] **M1 [core]** Ana sends `/member@BOT add Dad` in the group chat.
  **Expect:** "Dad is now a Placeholder Member of Flat 3B."
- [ ] **M2 [core]** Ana sends `/member@BOT rename dad Father` in the group chat.
  **Expect:** "Dad is now Father in Flat 3B."
- [ ] **M3 [core]** Ben sends `/member rename me Benny` in his private chat.
  **Expect:** "You are now Benny in Flat 3B. Your names in other Groups don't change."
- [ ] **M4 [core]** Ana sends `/member@BOT` in the group chat.
  **Expect:** "Flat 3B", then "Ana", "Benny", and "Father (Placeholder Member)".
- [ ] **M5** Ana sends `/member@BOT add benny` in the group chat.
  **Expect:** "Flat 3B already has a Member named Benny."
- [ ] **M6** Ana sends `/member@BOT rename benny Bob` in the group chat.
  **Expect:** "Only Benny can rename Benny."
- [ ] **M7** Ana sends `/member@BOT rename me @ana` in the group chat.
  **Expect:** "The name me and names that start with @ are reserved. Choose another name."
- [ ] **M8** Ana sends `/member@BOT remove father` in the group chat.
  **Expect:** "Its actions are add and rename." Removing a Member comes in milestone 6.

## P. Manage Groups

- [ ] **P1** Ana sends `/expense 20 groceries in:flat-3b` in her private chat.
  **Expect:** "Kitty can't record shared Expenses yet."
- [ ] **P2 [core]** Ana sends `/expense 8 groceries in:flat-3b split:me` in her private chat.
  **Expect:** "Expense €8.00 for Groceries from Cash", and today. Only Ana pays and shares this one, so it works. Cash is now €327.50.
- [ ] **P3 [core]** Ana sends `/group@BOT rename Flat 3C` in the group chat.
  **Expect:** one message, "Ana renamed Flat 3B to Flat 3C." There is no second reply.
- [ ] **P4** Ana changes the title of the Telegram group to `Party`, sends `/group@BOT`, and then changes the title back to `Flat 3B`.
  **Expect:** the Group is still named "Flat 3C".
- [ ] **P5** Ana sends `/group@BOT rename Personal` in the group chat.
  **Expect:** "The name Personal is reserved for your Personal Group. Choose another name."
- [ ] **P6 [core]** Ana sends `/group new Lisbon trip` in her private chat.
  **Expect:** "Lisbon trip is ready. Share this link to invite people:" with a link, and an **Add to a group chat** button. "The button works once, for 1 hour."
- [ ] **P7 [core]** Ana forwards that link to Ben. Ben opens it and taps **Start**.
  **Expect:** "You joined Lisbon trip as Ben. Change your name there with /member rename me \<name> in:lisbon-trip." His name here is Ben and not Benny, because a name belongs to one Group.
- [ ] **P8 [core]** Look at Ana's private chat.
  **Expect:** "Ben joined Lisbon trip" within a few seconds, because this Group has no chat.
- [ ] **P9** Ana sends `/group` in her private chat.
  **Expect:** "You are in more than one Group: Flat 3C and Lisbon trip. Name one with in:, such as in:flat-3c."
- [ ] **P10 [core]** Ana sends `/group in:lisbon` in her private chat.
  **Expect:** "Lisbon trip", "Ana (Group owner)", "Ben", and "This Group has no linked chat."
- [ ] **P11** Ana sends `/group@BOT in:lisbon` in the group chat.
  **Expect:** "is not the Group of this chat. Here you can manage only Flat 3C."
- [ ] **P12** Ana sends `/group invite in:personal` in her private chat.
  **Expect:** "No one can join a Personal Group."
- [ ] **P13** Ana sends `/group rename Home in:personal` in her private chat.
  **Expect:** "A Personal Group can't be renamed."

## L. Link and unlink a chat

First, Ana makes a second Telegram group named `Portugal`, with Ben in it and without the bot.

- [ ] **L1 [core]** Ana sends `/group link in:lisbon` in her private chat.
  **Expect:** "To record for Lisbon trip in a group chat, tap the button and choose the chat. The button works once, for 1 hour." with an **Add to a group chat** button.
- [ ] **L2** Ana taps the **older** button, from P6, and picks `Portugal`.
  **Expect:** the bot posts its welcome message, and then "This button doesn't work. A newer one replaced it, or the link is wrong."
- [ ] **L3 [core]** Ana taps the **new** button, from L1, and picks `Portugal`.
  **Expect:** "Ana linked this chat to Lisbon trip." If the bot is new in the chat, its welcome message comes too.
- [ ] **L4** Ana taps the same button again and picks `Portugal`.
  **Expect:** "This button has already been used. To get a new one, send /group link in our private chat."
- [ ] **L5** Ana sends `/group link in:lisbon` in her private chat.
  **Expect:** "Lisbon trip already has a chat. Send /group unlink first."
- [ ] **L6 [core]** Ana sends `/group unlink in:lisbon` in her private chat.
  **Expect:** in private, "The chat Portugal is no longer linked to Lisbon trip. The Group and its Transactions stay." In `Portugal`, "Ana unlinked this chat from Lisbon trip. The Group and its Transactions stay."
- [ ] **L7** Ana sends `/group unlink in:lisbon` again.
  **Expect:** "Lisbon trip has no chat to unlink."
- [ ] **L8 [core]** Ana removes the bot from the `Flat 3B` chat.
  **Expect:** Ana and Ben each get one private message: "Kitty was removed from the chat Flat 3B, so it no longer records for Flat 3C. The Group stays. To link it to a chat again, send /group link."
- [ ] **L9 [core]** Ana sends `/group link in:flat-3c` in her private chat, taps the button, and picks `Flat 3B`.
  **Expect:** the welcome message, and "Ana linked this chat to Flat 3C." The Group still has the same Members.
- [ ] **L10** Turn the `Flat 3B` chat into a supergroup: open the group's settings and make **Chat history for new members** visible. Then Ana sends `/group@BOT`, and `/group@BOT rename Flat 3B`.
  **Expect:** the bot posts no welcome message. `/group@BOT` still shows "Flat 3C" and its Members. The rename posts "Ana renamed Flat 3C to Flat 3B."
- [ ] **L11** In the `Flat 3B` chat, Ana turns on **Remain anonymous** in her own admin rights, and sends `/group@BOT`. Then she turns it off again.
  **Expect:** no reply while she is anonymous.
- [ ] **L12** Ana makes a Telegram group named `🏠🏠`, adds the bot, and sends `/start@BOT`.
  **Expect:** "Group chat is ready. To join it, tap the button. To give it a better name, send /group@BOT rename \<name>."

## F. When something stops

Ana's Cash is at €327.50 before this section.

- [ ] **F1 [core]** The backend stops for a moment. Run the first command, let Ana send `/expense 5 groceries` in her private chat, and run the second command within 10 seconds.

  ```sh
  docker compose -f local/compose.yaml stop backend
  docker compose -f local/compose.yaml start backend
  ```

  **Expect:** a late receipt, "Expense €5.00 for Groceries from Cash". `/account` shows "Cash €322.50 (default)", so it was recorded once.
- [ ] **F2** The backend stops for longer. Stop it, let Ana send `/expense 5 groceries`, and wait.
  **Expect:** after about 30 seconds, "Something went wrong on our side. Please send your command again shortly." Start the backend again. `/account` still shows "Cash €322.50 (default)".
- [ ] **F3 [core]** The bot stops. Run the first command, let Ana send `/expense 6 groceries`, wait a few minutes, and run the second command.

  ```sh
  docker compose -f local/compose.yaml stop bot
  docker compose -f local/compose.yaml start bot
  ```

  **Expect:** one receipt, "Expense €6.00 for Groceries from Cash". `/account` shows "Cash €316.50 (default)". The receipt shows only the date, so you can't check the time here.
- [ ] **F4** Ben blocks the bot in his private chat. Ana sends `/group rename Porto trip in:lisbon` in her private chat, and then `/group@BOT rename Flat 3D` in the `Flat 3B` chat. Then Ben unblocks the bot.
  **Expect:** Ana gets "Lisbon trip is now Porto trip." The group chat gets the message that ends in "to Flat 3D." as fast as before, so Ben's block holds up nobody. Ben gets no message about Porto trip, also not later.

## X. Logs

The logs must never name a person, a Group, a place, or an amount. Do this section before section E, because `down` deletes the logs.

- [ ] **X1 [core]** Search the logs for what you typed. Add the first names, Usernames, and Telegram ids of both accounts to the pattern.

  In PowerShell:

  ```powershell
  docker compose -f local/compose.yaml logs --no-color | Select-String -Pattern 'Pizza Hut|Lidl|weekly shopping|salary|Revolut|Flat 3|Lisbon|Portugal|Benny|Father|36[.,]90|240000'
  ```

  In a POSIX shell:

  ```sh
  docker compose -f local/compose.yaml logs --no-color | grep -iE 'Pizza Hut|Lidl|weekly shopping|salary|Revolut|Flat 3|Lisbon|Portugal|Benny|Father|36[.,]90|240000'
  ```

  **Expect:** no output.
- [ ] **X2** Read the bot's log with `docker compose -f local/compose.yaml logs bot`.
  **Expect:** each line is JSON. The warnings match section F, where you stopped the backend. There is no other warning or error that you can't explain.

## E. End

- [ ] **E1 [core]** Stop the whole stack and start it again. Then Ana sends `/account`.

  ```sh
  docker compose -f local/compose.yaml down
  docker compose -f local/compose.yaml up -d --wait
  ```

  **Expect:** "Cash €316.50 (default)", "Bank €3,663.10", "Revolut €0.00", and "Untracked −€4.50". A short run gives the same numbers.
- [ ] **E2 [core]** Clean up. Run `docker compose -f local/compose.yaml down -v`, empty `BACKEND_VERSION` and `BOT_VERSION` in `local/.env`, and delete the test groups in Telegram. Tell the other developer that the test bot is free again.

## Known differences

The specs and tickets decide what is correct. Here, version 1.2.0 and a document in the `kitty` repo disagree.

| Item | `docs/telegram-recording.md` in `kitty` | The bot | Why |
|---|---|---|---|
| J4 | "You are already in Flat 3B." | "You are already in this Group." | The bot's ticket chose this. The backend's refusal doesn't say which Group it is. |
| A18 | `/account rename visa credit-card` gives "Credit card". | It gives "credit-card", as typed. | The bot's ticket says that the name stays as typed. |

## What this list leaves out

The automated tests cover these, because they take too long by hand:

- The limits: 20 Accounts, 50 Groups, and 50 Members.
- A Link code that stops working after 1 hour.
- Notifications that are deleted after 30 days.
- A new version of the privacy notice.

Shared Expenses, `/loan`, `/settle`, `/balance`, and the Edit and Delete buttons come in milestone 4.
