// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

contract EventTicketPlatform is ERC721URIStorage, Ownable {

    // =========================================================================
    //  Custom Errors
    // =========================================================================

    error BadEventId();
    error EventInactive();
    error BadTokenId();
    error AlreadyInactive();
    error FeeTooHigh();
    error NoFunds();
    error NameRequired();
    error SupplyZero();
    error PriceZero();
    error SoldOut();
    error WrongPayment();
    error BadBuyer();
    error NoSeat();
    error WithdrawFailed();
    error NotListed();
    error AlreadyListed();
    error NotOwnerOfTicket();

    // =========================================================================
    //  Storage
    // =========================================================================

    uint256 private _nextTokenId;
    uint256 private _nextEventId;

    uint256 public platformFeePercent;
    uint256 public constant MAX_FEE = 1000; // 10% hard cap (basis points)
    uint256 public accumulatedFees;

    // =========================================================================
    //  Structs
    // =========================================================================

    struct Event {
        string  name;
        uint256 date;       // Unix timestamp — cleaner than a raw string
        string  venue;
        uint256 ticketPrice;
        uint256 totalSupply;
        uint256 ticketsMinted;
        bool    isActive;
        address organiser;  // So revenue split can reach them
    }

    struct TicketDetails {
        uint256 eventId;
        string  seatNumber;
        uint256 originalPrice;
        address originalBuyer;
    }

    struct Listing {
        address seller;
        uint256 price;
        bool    active;
    }

    // =========================================================================
    //  Mappings
    // =========================================================================

    mapping(uint256 => Event)         public events;
    mapping(uint256 => TicketDetails) public tickets;
    mapping(uint256 => uint256[])     private _eventTokens;
    mapping(uint256 => Listing)       public listings;          // tokenId => Listing
    mapping(address => uint256)       public pendingWithdrawals; // organiser earnings

    // =========================================================================
    //  Events
    // =========================================================================

    event EventCreated(uint256 indexed eventId, string name, uint256 ticketPrice, uint256 totalSupply);
    event EventDeactivated(uint256 indexed eventId);
    event TicketMinted(uint256 indexed tokenId, uint256 indexed eventId, address indexed buyer);
    event RevenueWithdrawn(address indexed to, uint256 amount);
    event PlatformFeeUpdated(uint256 oldFee, uint256 newFee);
    event TicketListed(uint256 indexed tokenId, address indexed seller, uint256 price);
    event TicketDelisted(uint256 indexed tokenId);
    event TicketResold(uint256 indexed tokenId, address indexed from, address indexed to, uint256 price);

    // =========================================================================
    //  Constructor
    // =========================================================================

    constructor(uint256 initialFeeBps)
        ERC721("EventTicket", "ETIX")
        Ownable(msg.sender)
    {
        if (initialFeeBps > MAX_FEE) revert FeeTooHigh();
        platformFeePercent = initialFeeBps;
    }

    // =========================================================================
    //  Modifiers
    // =========================================================================

    modifier validEvent(uint256 id) {
        if (id == 0 || id > _nextEventId) revert BadEventId();
        _;
    }

    modifier activeEvent(uint256 id) {
        if (!events[id].isActive) revert EventInactive();
        _;
    }

    modifier validTicket(uint256 id) {
        if (_ownerOf(id) == address(0)) revert BadTokenId();
        _;
    }

    // =========================================================================
    //  1. EVENT MANAGEMENT
    // =========================================================================

    /// @notice Create a new event. Only owner.
    /// @param date Unix timestamp of the event date.
    function createEvent(
        string  calldata name,
        uint256 date,
        string  calldata venue,
        uint256 ticketPrice,
        uint256 totalSupply,
        address organiser
    ) external onlyOwner {
        if (bytes(name).length == 0)  revert NameRequired();
        if (ticketPrice == 0)         revert PriceZero();
        if (totalSupply == 0)         revert SupplyZero();
        if (organiser == address(0))  revert BadBuyer();

        uint256 eid = ++_nextEventId;
        events[eid] = Event({
            name:          name,
            date:          date,
            venue:         venue,
            ticketPrice:   ticketPrice,
            totalSupply:   totalSupply,
            ticketsMinted: 0,
            isActive:      true,
            organiser:     organiser
        });

        emit EventCreated(eid, name, ticketPrice, totalSupply);
    }

    /// @notice Stop new minting for an event. Existing tickets are unaffected.
    function deactivateEvent(uint256 eid)
        external onlyOwner validEvent(eid)
    {
        if (!events[eid].isActive) revert AlreadyInactive();
        events[eid].isActive = false;
        emit EventDeactivated(eid);
    }

    /// @notice Return full event struct.
    function getEventDetails(uint256 eid)
        external view validEvent(eid)
        returns (Event memory)
    {
        return events[eid];
    }

    // =========================================================================
    //  2. PRIMARY SALE — MINTING
    //     FIX: Anyone can buy. msg.sender is the buyer.
    //          Fee is split between platform and organiser.
    // =========================================================================

    /// @notice Buy and mint a ticket NFT. msg.value must equal ticketPrice.
    function mintTicket(
        uint256 eventId,
        string  calldata seatNumber,
        string  calldata metadataURI
    )
        external payable
        validEvent(eventId) activeEvent(eventId)
    {
        Event storage ev = events[eventId];

        if (ev.ticketsMinted >= ev.totalSupply) revert SoldOut();
        if (msg.value != ev.ticketPrice)         revert WrongPayment();
        if (bytes(seatNumber).length == 0)       revert NoSeat();

        // --- Fee split ---
        uint256 platformCut  = (msg.value * platformFeePercent) / 10000;
        uint256 organiserCut = msg.value - platformCut;

        unchecked {
            accumulatedFees                     += platformCut;
            pendingWithdrawals[ev.organiser]    += organiserCut;
            ev.ticketsMinted++;
        }

        uint256 tokenId = ++_nextTokenId;

        tickets[tokenId] = TicketDetails({
            eventId:       eventId,
            seatNumber:    seatNumber,
            originalPrice: ev.ticketPrice,
            originalBuyer: msg.sender
        });

        _eventTokens[eventId].push(tokenId);

        _safeMint(msg.sender, tokenId);
        _setTokenURI(tokenId, metadataURI);

        emit TicketMinted(tokenId, eventId, msg.sender);
    }

    // =========================================================================
    //  3. SECONDARY MARKET — RESALE
    // =========================================================================

    /// @notice List your ticket for resale. Contract must be approved first.
    function listTicket(uint256 tokenId, uint256 price)
        external validTicket(tokenId)
    {
        if (ownerOf(tokenId) != msg.sender) revert NotOwnerOfTicket();
        if (listings[tokenId].active)       revert AlreadyListed();
        if (price == 0)                     revert PriceZero();

        listings[tokenId] = Listing({ seller: msg.sender, price: price, active: true });
        emit TicketListed(tokenId, msg.sender, price);
    }

    /// @notice Cancel your listing.
    function delistTicket(uint256 tokenId)
        external validTicket(tokenId)
    {
        if (listings[tokenId].seller != msg.sender) revert NotOwnerOfTicket();
        delete listings[tokenId];
        emit TicketDelisted(tokenId);
    }

    /// @notice Buy a resale ticket. msg.value must equal listing price.
    ///         Platform takes its cut; seller gets the rest.
    function buyResaleTicket(uint256 tokenId)
        external payable validTicket(tokenId)
    {
        Listing storage lst = listings[tokenId];
        if (!lst.active)              revert NotListed();
        if (msg.value != lst.price)   revert WrongPayment();

        uint256 platformCut = (msg.value * platformFeePercent) / 10000;
        uint256 sellerCut   = msg.value - platformCut;

        address seller = lst.seller;
        delete listings[tokenId];   // Clear before transfer (reentrancy guard)

        unchecked {
            accumulatedFees              += platformCut;
            pendingWithdrawals[seller]   += sellerCut;
        }

        _transfer(seller, msg.sender, tokenId);
        emit TicketResold(tokenId, seller, msg.sender, msg.value);
    }

    // =========================================================================
    //  4. WITHDRAWALS
    // =========================================================================

    /// @notice Organisers (and sellers) pull their earnings. Pull > Push pattern.
    function withdrawEarnings() external {
        uint256 amt = pendingWithdrawals[msg.sender];
        if (amt == 0) revert NoFunds();
        pendingWithdrawals[msg.sender] = 0;
        (bool ok, ) = payable(msg.sender).call{value: amt}("");
        if (!ok) revert WithdrawFailed();
        emit RevenueWithdrawn(msg.sender, amt);
    }

    /// @notice Platform owner withdraws accumulated fee revenue.
    function withdrawRevenue() external onlyOwner {
        uint256 amt = accumulatedFees;
        if (amt == 0) revert NoFunds();
        accumulatedFees = 0;
        (bool ok, ) = payable(owner()).call{value: amt}("");
        if (!ok) revert WithdrawFailed();
        emit RevenueWithdrawn(owner(), amt);
    }

    // =========================================================================
    //  5. ADMIN
    // =========================================================================

    /// @notice Set platform fee in basis points (max 10%).
    function setPlatformFee(uint256 newFeeBps) external onlyOwner {
        if (newFeeBps > MAX_FEE) revert FeeTooHigh();
        emit PlatformFeeUpdated(platformFeePercent, newFeeBps);
        platformFeePercent = newFeeBps;
    }

    // =========================================================================
    //  View Helpers
    // =========================================================================

    /// @notice All tokenIds minted for an event.
    function getEventTokens(uint256 eid)
        external view validEvent(eid)
        returns (uint256[] memory)
    {
        return _eventTokens[eid];
    }

    /// @notice Check if a wallet owns any ticket for a given event.
    function walletTicketsForEvent(uint256 eid, address wallet)
        external view validEvent(eid)
        returns (uint256[] memory)
    {
        uint256[] memory all    = _eventTokens[eid];
        uint256   count         = 0;

        for (uint256 i = 0; i < all.length; i++) {
            if (_ownerOf(all[i]) == wallet) count++;
        }

        uint256[] memory result = new uint256[](count);
        uint256   idx           = 0;

        for (uint256 i = 0; i < all.length; i++) {
            if (_ownerOf(all[i]) == wallet) result[idx++] = all[i];
        }

        return result;
    }

    receive() external payable {
        unchecked { accumulatedFees += msg.value; }
    }
}
