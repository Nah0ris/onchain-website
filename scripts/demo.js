// scripts/demo.js
// Runs the full DeTickets flow on a local Hardhat node for demo purposes.
// Run with: npx hardhat run scripts/demo.js
//
// For Sepolia (after deploying first):
//   npx hardhat run scripts/demo.js --network sepolia

const { ethers } = require("hardhat");
const fs = require("fs");

// ─── Helpers ────────────────────────────────────────────────────────────────

function log(label, value) {
  console.log(`  ${label.padEnd(22)}: ${value}`);
}

function section(title) {
  console.log(`\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`);
  console.log(`  ${title}`);
  console.log(`━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━`);
}

// ─── Main ───────────────────────────────────────────────────────────────────

async function main() {
  // Grab signers — owner, buyer1, buyer2 (resale buyer)
  const [owner, buyer1, buyer2] = await ethers.getSigners();

  // ── 1. CONNECT TO CONTRACT ──────────────────────────────────────────────

  let contractAddress;

  // If deployed.json exists (from deploy.js), use that address
  if (fs.existsSync("deployed.json")) {
    const data = JSON.parse(fs.readFileSync("deployed.json", "utf8"));
    contractAddress = data.contractAddress;
    section("Connecting to deployed contract");
    log("Address", contractAddress);
  } else {
    // Otherwise deploy fresh on local node
    section("Deploying fresh on local Hardhat node");
    const DeTickets = await ethers.getContractFactory("EventTicketPlatform");
    const contract  = await DeTickets.deploy(500); // 5% fee
    await contract.waitForDeployment();
    contractAddress = await contract.getAddress();
    log("Address", contractAddress);
  }

  const DeTickets = await ethers.getContractFactory("EventTicketPlatform");
  const contract  = DeTickets.attach(contractAddress);

  // ── 2. CREATE EVENT ─────────────────────────────────────────────────────

  section("Step 1 — Create Event (owner only)");

  const eventDate  = Math.floor(Date.now() / 1000) + 7 * 24 * 60 * 60; // 1 week from now
  const ticketPrice = ethers.parseEther("0.01");                          // 0.01 ETH

  const createTx = await contract.connect(owner).createEvent(
    "DeTickets Launch Party",
    eventDate,
    "Chennai, India",
    ticketPrice,
    100,          // total supply
    owner.address // organiser (owner collects revenue for demo)
  );
  const createReceipt = await createTx.wait();

  // Pull eventId from emitted event
  const createdEvent = createReceipt.logs
    .map((log) => { try { return contract.interface.parseLog(log); } catch { return null; } })
    .find((e) => e && e.name === "EventCreated");

  const eventId = createdEvent.args.eventId;

  log("Event ID",     eventId.toString());
  log("Name",         "DeTickets Launch Party");
  log("Ticket Price", "0.01 ETH");
  log("Total Supply", "100");
  log("Tx Hash",      createTx.hash);

  // ── 3. MINT TICKET (PRIMARY SALE) ───────────────────────────────────────

  section("Step 2 — Buyer1 Mints a Ticket (Primary Sale)");

  const mintTx = await contract.connect(buyer1).mintTicket(
    eventId,
    "A-12",
    "ipfs://QmExampleMetadataCID/1", // replace with real IPFS CID in production
    { value: ticketPrice }
  );
  const mintReceipt = await mintTx.wait();

  const mintedEvent = mintReceipt.logs
    .map((log) => { try { return contract.interface.parseLog(log); } catch { return null; } })
    .find((e) => e && e.name === "TicketMinted");

  const tokenId = mintedEvent.args.tokenId;

  log("Token ID",     tokenId.toString());
  log("Seat",         "A-12");
  log("Buyer",        buyer1.address);
  log("Paid",         "0.01 ETH");
  log("Tx Hash",      mintTx.hash);

  // Verify ticket details on-chain
  const ticketDetails = await contract.tickets(tokenId);
  log("Stored eventId",  ticketDetails.eventId.toString());
  log("Original buyer",  ticketDetails.originalBuyer);

  // ── 4. LIST TICKET FOR RESALE ───────────────────────────────────────────

  section("Step 3 — Buyer1 Lists Ticket for Resale");

  const resalePrice = ethers.parseEther("0.015"); // 50% markup

  // Buyer1 must approve the contract to transfer their NFT
  const approveTx = await contract.connect(buyer1).approve(contractAddress, tokenId);
  await approveTx.wait();
  log("Approval Tx", approveTx.hash);

  const listTx = await contract.connect(buyer1).listTicket(tokenId, resalePrice);
  await listTx.wait();

  log("Token ID",      tokenId.toString());
  log("Resale Price",  "0.015 ETH");
  log("Seller",        buyer1.address);
  log("Tx Hash",       listTx.hash);

  // Verify listing
  const listing = await contract.listings(tokenId);
  log("Listing active", listing.active.toString());
  log("Listing price",  ethers.formatEther(listing.price) + " ETH");

  // ── 5. BUY RESALE TICKET ────────────────────────────────────────────────

  section("Step 4 — Buyer2 Buys the Resale Ticket");

  const buyer2BalanceBefore = await ethers.provider.getBalance(buyer2.address);

  const resaleBuyTx = await contract.connect(buyer2).buyResaleTicket(
    tokenId,
    { value: resalePrice }
  );
  await resaleBuyTx.wait();

  log("Token ID",   tokenId.toString());
  log("New Owner",  buyer2.address);
  log("Paid",       "0.015 ETH");
  log("Tx Hash",    resaleBuyTx.hash);

  // Verify ownership transferred
  const newOwner = await contract.ownerOf(tokenId);
  log("On-chain owner", newOwner);
  console.log(`\n  ✅ Owner is buyer2: ${newOwner === buyer2.address}`);

  // ── 6. CHECK EARNINGS ───────────────────────────────────────────────────

  section("Step 5 — Check Pending Earnings");

  const ownerEarnings  = await contract.pendingWithdrawals(owner.address);
  const buyer1Earnings = await contract.pendingWithdrawals(buyer1.address);
  const platformFees   = await contract.accumulatedFees();

  log("Owner (organiser)", ethers.formatEther(ownerEarnings) + " ETH");
  log("Buyer1 (reseller)", ethers.formatEther(buyer1Earnings) + " ETH");
  log("Platform fees",     ethers.formatEther(platformFees) + " ETH");

  // ── 7. WITHDRAW ─────────────────────────────────────────────────────────

  section("Step 6 — Withdrawals");

  if (buyer1Earnings > 0n) {
    const withdrawTx = await contract.connect(buyer1).withdrawEarnings();
    await withdrawTx.wait();
    log("Buyer1 withdrew", ethers.formatEther(buyer1Earnings) + " ETH");
    log("Tx Hash", withdrawTx.hash);
  }

  if (platformFees > 0n) {
    const revTx = await contract.connect(owner).withdrawRevenue();
    await revTx.wait();
    log("Platform withdrew", ethers.formatEther(platformFees) + " ETH");
    log("Tx Hash", revTx.hash);
  }

  // ── 8. WALLET QUERY ─────────────────────────────────────────────────────

  section("Step 7 — Query Wallet Tickets");

  const buyer2Tickets = await contract.walletTicketsForEvent(eventId, buyer2.address);
  log("Buyer2 tickets", buyer2Tickets.map((t) => t.toString()).join(", "));

  const eventTokens = await contract.getEventTokens(eventId);
  log("Total minted", eventTokens.length.toString());

  // ── SUMMARY ─────────────────────────────────────────────────────────────

  section("✅ Full Flow Complete — Demo Ready");
  console.log(`
  Contract   : ${contractAddress}
  Etherscan  : https://sepolia.etherscan.io/address/${contractAddress}
  OpenSea    : https://testnets.opensea.io/assets/sepolia/${contractAddress}

  Flow covered:
    ✅ Event created
    ✅ Primary ticket minted by buyer
    ✅ Ticket listed for resale
    ✅ Resale ticket purchased by second wallet
    ✅ Earnings split between platform + seller
    ✅ Withdrawals executed
    ✅ Wallet query working
  `);
}

main().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
