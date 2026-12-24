# Kitty

Kitty records money that people spend, move, and earn, alone or in small groups, and shows who paid, who owes whom, and where the money went by category.

## People and groups

**User**:
A person in Kitty, independent of any chat app. A User owns Accounts and can be a Member of many Groups.
_Avoid_: Customer, Telegram user, profile

**Channel**:
An app a User talks to Kitty through, such as Telegram. A User links one or more Channel identities.
_Avoid_: Platform, client, frontend, messenger

**Channel identity**:
A User's account in one Channel, such as a Telegram account. A User can have several, one per Channel.
_Avoid_: Telegram user, login

**Username**:
A Channel identity's public name in its Channel, such as a Telegram @username. Kitty keeps only the latest one, without the @. A Channel identity may have none, and one Username names at most one Channel identity in a Channel at a time, ignoring case.
_Avoid_: Handle, nickname

**Group**:
A set of one or more people who record shared Transactions together.
_Avoid_: Team, household, room

**Personal Group**:
The Group every User gets at sign-up, with only them as a Member, for money no one else shares. No one else can ever join it, and it is never linked to a Channel chat.
_Avoid_: Private group, solo group, my group

**Member**:
A User's place in one Group, or a Placeholder Member.
_Avoid_: Participant, groupmate

**Group owner**:
The one User Member of a Group who may remove other Members and hand the role to someone else.
_Avoid_: Admin, creator, organizer, owner (alone)

**Former Member**:
A Member who left a Group or was removed from it. They keep their Book but have no rights in the Group and can't be named on new Transactions.
_Avoid_: Ex-member, inactive member

**Placeholder Member**:
A Member with no User behind it, added by name so the person can pay or have a Share before they join. It is the Members' own note about someone and has no rights.
_Avoid_: Guest, ghost, dummy member

**Claim**:
A User taking over a Placeholder Member, so that Member becomes theirs. The User claims by joining with an Invite code tied to that Placeholder Member.
_Avoid_: Merge, link, adopt

**Erasure**:
Removing a User from Kitty, at their request or after long inactivity. Their shared Transactions stay with a Placeholder Member.
_Avoid_: Account deletion, delete account, unsubscribe

**Invite code**:
A code Kitty issues so a User can join a Group. A Channel may show it as a link, but the code belongs to Kitty.
_Avoid_: Invite link, Telegram link

**Link code**:
A single-use code Kitty issues so a Member can link a Group to a Channel chat. It stops working after 1 hour, and a new one for the same Group cancels the old one. No one joins a Group with it.
_Avoid_: Invite code, link token, startgroup code

**Channel chat**:
A conversation in a Channel that is linked to one Group, such as a Telegram group chat. A Group has at most one Channel chat in each Channel. Being in the chat does not make someone a Member.
_Avoid_: Group chat, room

**Notification**:
A message Kitty sends to a User or a Group through a Channel, such as telling Ben what his Share of an Expense is.
_Avoid_: Alert, push, message

## Money holders

**Account**:
A place that holds one User's money, such as cash or a bank account, with an opening balance. It belongs to the User, not to a Group, so one Account can pay for Expenses in many Groups. Untracked money is the only Account with no opening balance.
_Avoid_: Wallet, source, bank

**Default Account**:
The Account Kitty picks first when a User records a Transaction themselves. A User's first Account becomes it, and it is never Untracked money. A new User has none until they add an Account.
_Avoid_: Main account, primary account

**Closed Account**:
An Account its owner no longer uses. It keeps its history and its name, but nothing new can be recorded on it until its owner reopens it.
_Avoid_: Archived account, inactive account, deleted account

**Untracked money**:
The Account that holds money with no real Account yet: money someone else recorded on a User's or Placeholder Member's behalf, or money a User recorded before they added any Account. It stays there until the owner moves it to a real Account. Every User has one for all their Groups, and every Placeholder Member has its own.
_Avoid_: Unknown account, pending account

## Transactions

**Transaction**:
Any recorded movement of money. Every Transaction is exactly one kind: Expense, Transfer, Income, Loan, or Settlement.
_Avoid_: Row, entry, cost, record

**Expense**:
Money spent, with an amount, a Payer, the Account it left, a Category, an optional Merchant, and a Split.
_Avoid_: Cost, purchase, spending

**Transfer**:
Money moved between two Accounts owned by the same User.
_Avoid_: Move, internal transaction

**Income**:
Money that enters an Account from outside the app, such as a salary.
_Avoid_: Deposit, earning

**Loan**:
Money one Member gives another in the same Group that is expected back. It is not spending, so it never counts toward Category totals.
_Avoid_: Lending, advance, credit

**Settlement**:
Money one Member pays another inside a Group to reduce either their Shared balance or their Loan balance, and it says which one. A loan Settlement reduces the overall Loan balance, not a specific Loan.
_Avoid_: Payback, reimbursement, repayment

**Posting**:
One signed amount on one Ledger account. A Transaction has two or more Postings, and each User's Postings on it sum to zero.
_Avoid_: Entry, row, line

**Party**:
A Member with a Posting on a Transaction, such as the Payer or a Member with a Share. The Member who recorded a Transaction is not a Party unless they have a Posting on it.
_Avoid_: Participant, involved Member

**Note**:
Optional free text a User adds to a Transaction, such as "salary".
_Avoid_: Comment, description, memo

**Transaction date**:
The calendar day a Transaction counts toward in statistics, set from when it happened, in the time zone of the person who recorded or last re-dated it. It doesn't change when that person later changes time zone.
_Avoid_: Booking date, value date, created date

**Ledger account**:
Anything Postings add up to, such as a User's Account, a User's Category total, or what one Member owes another.
_Avoid_: Account, bucket

**Book**:
All the Ledger accounts of one User or Placeholder Member, and the Postings on them. Each person's balances come only from their own Book.
_Avoid_: Ledger, wallet

## Balances

**Account balance**:
The money an Account holds: the sum of all its Postings, including its opening balance.
_Avoid_: Wallet balance, funds

**Shared balance**:
What one Member owes another in a Group because of Expense Shares.
_Avoid_: Debt, tab

**Loan balance**:
What one Member owes another in a Group because of Loans. It is kept apart from the Shared balance.
_Avoid_: Loan debt, credit

## Expense details

**Payer**:
The Member whose Account paid for an Expense.
_Avoid_: Spender, buyer

**Split**:
How one Expense's amount is divided among Members.
_Avoid_: Portion, ratio, division

**Share**:
One Member's part of a Split, in money.
_Avoid_: Portion, cut

**Category**:
The label that says what an Expense was for, such as groceries or utilities. Each Group has its own Categories, which its Members manage.
_Avoid_: Type, tag

**Category total**:
The sum of Shares in one Category over a period, for one User or for one Group. It counts what the spending cost each Member, not what the Payer paid.
_Avoid_: Category spend, category sum

**Merchant**:
The store or business an Expense was paid to.
_Avoid_: Shop, vendor, store name

## Data protection

**Log rule**:
Logs and crash reports name a User or a Placeholder Member only by their internal id, never by their name, their id in a Channel, their Username, or an amount.
_Avoid_: PII filter, privacy rule
