# Kitty

Kitty records money that people spend, move, and earn, alone or in small groups, and shows who paid, who owes whom, and where the money went by category.

## People and groups

**User**:
A person in Kitty, independent of any chat app. A User owns Accounts and can be a Member of many Groups.
_Avoid_: Customer, Telegram user, profile

**Channel**:
An app a User talks to Kitty through, such as Telegram. A User links one or more Channel identities.
_Avoid_: Platform, client, frontend, messenger

**Personal Group**:
The Group every User gets at sign-up, with only them as a Member, for money no one else shares. No one else can ever join it, and it is never linked to a Channel chat.
_Avoid_: Private group, solo group, my group

## Money holders

**Account**:
A place that holds one User's money, such as cash or a bank account, with an opening balance. It belongs to the User, not to a Group, so one Account can pay for Expenses in many Groups. Untracked money is the only Account with no opening balance.
_Avoid_: Wallet, source, bank

## Transactions

**Transaction**:
Any recorded movement of money. Every Transaction is exactly one kind: Expense, Transfer, Income, Loan, or Settlement.
_Avoid_: Row, entry, cost, record

## Expense details

**Category**:
The label that says what an Expense was for, such as groceries or utilities. Each Group has its own Categories, which its Members manage.
_Avoid_: Type, tag

**Merchant**:
The store or business an Expense was paid to.
_Avoid_: Shop, vendor, store name
