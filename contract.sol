//SPDX-License-Identifier: MIT

pragma solidity >=0.8.0 <0.9.0;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Capped} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Capped.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title ZubaTheSuperDog
 * @dev This contract implements an ERC20 token with a fixed supply, trading restrictions, and tax functionality.
 * @notice Includes features like blacklisting, whitelisting, transaction delays, max holding limits, and sell taxes.
 */
contract ZubaTheSuperDog is ERC20, ERC20Capped, Ownable {
    /* Errors*/
    /// @notice Error thrown when a blacklisted address tries to perform an action
    error ZubaTheSuperDog__IsBlacklisted();
    /// @notice Error thrown when trading is disabled and a non-exempt address tries to trade
    error ZubaTheSuperDog__TradingDisabled();
    /// @notice Error thrown when a transfer would exceed max holding limit
    error ZubaTheSuperDog__MaxHoldingExceeded();
    /// @notice Error thrown when transaction delay period hasn't passed
    error ZubaTheSuperDog__TransactionDelayNotPassed();
    /// @notice Error thrown when an invalid address is provided
    error ZubaTheSuperDog__InvalidAddress();
    /// @notice Error thrown when trying to mint more than the maximum supply
    error ZubaTheSuperDog__ExceedMaxSupply();
    /// @notice Error thrown when a sell transaction exceeds the maximum allowed amount
    error ZubaTheSuperDog__MaxSellTxAmountExceeded();
    /// @notice Error thrown when a buy transaction exceeds the maximum allowed amount
    error ZubaTheSuperDog__MaxBuyTxAmountExceeded();

    /* State variables */
    /// @notice Maximum token supply (capped)
    uint256 private constant MAX_SUPPLY = 500_000_000_000 * 1e18; // 500 billion tokens
    /// @notice Mapping of blacklisted addresses
    mapping(address wallet => bool) private blacklists;
    /// @notice Mapping of whitelisted addresses (exempt from restrictions)
    mapping(address wallet => bool) private whitelists;
    /// @notice Mapping of valid trading pairs for sell tax calculation
    mapping(address pairAddress => bool) private s_lpPairs;
    /// @notice address where buy taxes are sent
    address private s_buyTaxAddress;
    /// @notice Liquidity pool address where sell taxes are sent
    address private s_sellTaxLpAddress;
    /// @notice constant sell tax percentage (0-1000)
    uint16 private s_sellTaxPercentage = 100; // 0-100 * 10 for 0.1% precision
    /// @notice constant buy tax percentage (0-1000)
    uint16 private s_buyTaxPercentage = 5; // 0-100 * 10 for 0.1% precision
    /// @notice boolean to enable/disable bot protection features
    bool private s_botProtection = true;
    /// @notice boolean to enable/disable trading
    bool private s_tradingEnabled = false;

    // The below constants and mapping are used to limit botting of the token.
    /// @notice Maximum percentage of total supply a single address can hold (5%)
    uint256 private s_maxHoldingPercentage = 5;
    /// @notice Minimum time between transactions (1.5 minutes)
    uint256 private constant TRANSACTION_DELAY = 1.5 minutes;
    /// @notice Mapping tracking last transaction time for each address
    mapping(address => uint256) private s_lastTransactionTime;
    /// @notice Maximum sell transaction amount (0.5% = 50 basis points)
    uint256 private s_maxSellPercentage = 50; // 0.5% (50 basis points)
    uint256 private s_sellMaxTxAmount = (MAX_SUPPLY * 50) / 10000;

    /// @notice Maximum buy transaction amount (2% = 200 basis points)
    uint256 private s_maxBuyPercentage = 200; // 2% (200 basis points)
    uint256 private s_buyMaxTxAmount = (MAX_SUPPLY * 200) / 10000;

    /// @notice Emitted when an address is whitelisted
    event Whitelisted(address indexed);
    /// @notice Emitted when an address is unwhitelisted
    event Unwhitelisted(address indexed);
    /// @notice Emitted when an address is blacklisted
    event Blacklisted(address indexed);
    /// @notice Emitted when an address is unblacklisted
    event Unblacklisted(address indexed);

    /* Modifiers */
    /**
     * @dev Modifier to check if sender is blacklisted
     * @param sender Address to check
     * @notice Reverts if address is blacklisted
     */
    modifier checkBlacklisted(address sender) {
        if (blacklists[sender]) {
            revert ZubaTheSuperDog__IsBlacklisted();
        }
        _;
    }    

    /**
     * @dev Modifier to enforce transaction delay
     * @notice Reverts if transaction delay hasn't passed (unless whitelisted)
     * @notice Updates last transaction time for non-whitelisted addresses
     */
    modifier checkTransactionDelay() {
        if (s_botProtection) {
            address sender = msg.sender;
            bool isExempt = whitelists[sender] || 
                        s_lpPairs[sender] ||
                        sender == owner() || 
                        sender == s_buyTaxAddress;
                        
            if (!isExempt) {
                uint256 lastTxTime = s_lastTransactionTime[sender];
                if (lastTxTime != 0 && lastTxTime + TRANSACTION_DELAY >= block.timestamp) {
                    revert ZubaTheSuperDog__TransactionDelayNotPassed();
                }
                s_lastTransactionTime[sender] = block.timestamp;
            }
        }
        _;
    }

    /**
     * @dev Modifier to enforce max holding limit
     * @param recipient Address receiving tokens
     * @param amount Amount of tokens being transferred
     * @notice Reverts if transfer would exceed max holding limit (unless whitelisted or sending to contract/owner)
     */
    modifier checkMaxHolding(address recipient, uint256 amount) {
        bool isExempt = recipient == address(this) || 
                    recipient == owner() || 
                    s_lpPairs[recipient] ||
                    whitelists[recipient] || 
                    recipient == s_buyTaxAddress;
        
        if (!isExempt) {
            uint256 recipientBalance = balanceOf(recipient);
            uint256 newBalance = recipientBalance + amount;
            if (newBalance > ((s_maxHoldingPercentage * MAX_SUPPLY) / 100)) {
                revert ZubaTheSuperDog__MaxHoldingExceeded();
            }
        }
        _;
    }

    modifier checkMaxTransactions(address sender, address recipient, uint256 amount) {
        if(s_lpPairs[recipient]) {
            bool isExempt = sender == address(this) || 
                        sender == owner() || 
                        s_lpPairs[sender] ||
                        whitelists[sender] || 
                        sender == s_buyTaxAddress;
            if (!isExempt) {
                if (amount > s_sellMaxTxAmount)
                    revert ZubaTheSuperDog__MaxSellTxAmountExceeded();
         }
        } else if (s_lpPairs[sender])  {
            bool isExempt = recipient == address(this) || 
                        recipient == owner() || 
                        s_lpPairs[recipient] ||
                        whitelists[recipient] || 
                        recipient == s_buyTaxAddress;
            if (!isExempt) {
                if (amount > s_buyMaxTxAmount)
                    revert ZubaTheSuperDog__MaxBuyTxAmountExceeded();
            }
        }
        _;
    }

    /**
     * @dev Initializes the contract
     * @param _name Token name
     * @param _symbol Token symbol
     * @param _buyTaxAddress Address where sell taxes are sent
     * @notice Sets initial supply cap to MAX_SUPPLY
     */
    constructor (string memory _name, string memory _symbol, address _buyTaxAddress) 
        ERC20(_name, _symbol) 
        ERC20Capped(MAX_SUPPLY) 
        Ownable(msg.sender)
    {
        if (_buyTaxAddress == address(0)) revert ZubaTheSuperDog__InvalidAddress();
        s_buyTaxAddress = _buyTaxAddress;
        _mint(msg.sender, MAX_SUPPLY);
    }

    /**
     * @dev Blacklists an address
     * @param wallet Address to blacklist
     * @notice Only callable by owner
     * @notice Blacklisted addresses cannot transfer tokens
     */
    function blacklist(address wallet) external onlyOwner {
        blacklists[wallet] = true;
        emit Blacklisted(wallet);
    }

    /**
     * @dev Removes address from blacklist
     * @param wallet Address to unblacklist
     * @notice Only callable by owner
     */
    function unblacklist(address wallet) external onlyOwner {
        blacklists[wallet] = false;
        emit Unblacklisted(wallet);
    }

    /**
     * @dev Whitelists an address
     * @param wallet Address to whitelist
     * @notice Only callable by owner
     * @notice Whitelisted addresses are exempt from transaction delays and max holding limits
     */
    function whitelist(address wallet) external onlyOwner {
        whitelists[wallet] = true;
        emit Whitelisted(wallet);
    }

    /**
     * @dev Removes address from whitelist
     * @param wallet Address to unwhitelist
     * @notice Only callable by owner
     */
    function unwhitelist(address wallet) external onlyOwner {
        whitelists[wallet] = false;
        emit Unwhitelisted(wallet);
    }

    /**
     * @dev Adds a trading pair for sell tax calculation
     * @param lpAddress Address of the trading pair
     * @notice Only callable by owner
     * @notice Reverts if pairAddress is zero address
     */
    function addLpPair(address lpAddress) external onlyOwner {
        if (lpAddress == address(0)) revert ZubaTheSuperDog__InvalidAddress();
        s_lpPairs[lpAddress] = true;
    }

    /**
     * @dev Enables or disables bot protection features
     * @param enabled True to enable, false to disable
     * @notice Only callable by owner
     */
    function setBotProtection(bool enabled) external onlyOwner {
        s_botProtection = enabled;
    }

    /**
     * @dev Sets the buy tax address
     * @param newAddress New address to set as buy tax address
     * @notice Only callable by owner
     * @notice Reverts if newAddress is zero address
     */
    function setBuyTaxAddress(address newAddress) external onlyOwner {
        if (newAddress == address(0)) revert ZubaTheSuperDog__InvalidAddress();
        s_buyTaxAddress = newAddress;
    }

    /**
     * @dev Sets the sell tax LP address
     * @param newAddress New address to set as sell tax LP address
     * @notice Only callable by owner
     * @notice Reverts if newAddress is zero address
     */
    function setSellTaxLpAddress(address newAddress) external onlyOwner {
        if (newAddress == address(0)) revert ZubaTheSuperDog__InvalidAddress();
        s_sellTaxLpAddress = newAddress;
    }

    /**
     * @dev Sets the max holding percentage
     * @param newPercentage New max holding percentage (0-100 for 0.1% precision)
     * @notice Only callable by owner
     */
    function setMaxHoldingPercentage(uint16 newPercentage) external onlyOwner {
        require(newPercentage <= 100, "Max holding percentage must not exceed 100%");
        s_maxHoldingPercentage = newPercentage;
    }

    /**
     * @dev Sets the sell tax percentage
     * @param newPercentage New sell tax percentage (0-1000 for 0.1% precision)
     * @notice Only callable by owner
     */
    function setSellTaxPercentage(uint16 newPercentage) external onlyOwner {
        require(newPercentage <= 1000, "Tax percentage must not exceed 100%");
        s_sellTaxPercentage = newPercentage;
    }

    /**
     * @dev Sets the buy tax percentage
     * @param newPercentage New buy tax percentage (0-1000 for 0.1% precision)
     * @notice Only callable by owner
     */
    function setBuyTaxPercentage(uint16 newPercentage) external onlyOwner {
        require(newPercentage <= 1000, "Tax percentage must not exceed 100%");
        s_buyTaxPercentage = newPercentage;       
    }

    /**
     * @dev Sets the sell max transaction
     * @param newPercentage New max sell max transaction percentage (0-1000 for 0.1% precision)
     * @notice Only callable by owner
     */
    function setSellMaxTxAmount(uint256 newPercentage) external onlyOwner {
        require(newPercentage <= 1000, "Sell max percentage must not exceed 100%");
        s_maxSellPercentage = newPercentage;
        s_sellMaxTxAmount = (MAX_SUPPLY * newPercentage) / 10000;
    }

    /**
     * @dev Sets the buy max transaction
     * @param newPercentage New max buy max transaction percentage (0-1000 for 0.1% precision)
     * @notice Only callable by owner
     */
    function setBuyMaxTxAmount(uint256 newPercentage) external onlyOwner {
        require(newPercentage <= 1000, "Buy max percentage must not exceed 100%");
        s_maxBuyPercentage = newPercentage;
        s_buyMaxTxAmount = (MAX_SUPPLY * newPercentage) / 10000;
    }
        
    /**
     * @dev Enables or disables trading
     * @param enabled True to enable, false to disable
     * @notice Only callable by owner
     */
    function setTradingEnabled(bool enabled) external onlyOwner {
        s_tradingEnabled = enabled;
    }

    /* Getters */
    /**
     * @dev Checks if address is blacklisted
     * @param wallet Address to check
     * @return bool True if address is blacklisted
     */
    function isBlacklisted(address wallet) external view returns (bool) {
        return blacklists[wallet];
    }

    /**
     * @dev Checks if address is whitelisted
     * @param wallet Address to check
     * @return bool True if address is whitelisted
     */
    function isWhitelisted(address wallet) external view returns (bool) {
        return whitelists[wallet];
    }

    /**
     * @dev Returns maximum token supply
     * @return uint256 MAX_SUPPLY constant
     */
    function getMaxSupply() external pure returns (uint256) {
        return MAX_SUPPLY;
    }

    /**
     * @dev Returns the buy tax address
     * @return address Buy tax address
     */
    function buyTaxAddress() external view returns (address) {
        return s_buyTaxAddress;
    }
    
    /**
     * @dev Returns the sell tax LP address
     * @return address Sell tax LP address
     */
    function sellTaxLpAddress() external view returns (address) {
        return s_sellTaxLpAddress;
    }
    /**
     * @dev Returns max holding percentage
     * @return uint256 MAX_HOLDING_PERCENTAGE constant
     */
    function getMaxHoldingPercentage() external view returns (uint256) {
        return s_maxHoldingPercentage;
    }

    /**
     * @dev Returns max sell percentage
     * @return uint256 MAX_SALE_PERCENTAGE constant
     */
    function getMaxSellPercentage() external view returns (uint256) {
        return s_maxSellPercentage;
    }

    /**
     * @dev Returns max buy percentage
     * @return uint256 MAX_BUY_PERCENTAGE constant
     */
    function getMaxBuyPercentage() external view returns (uint256) {
        return s_maxBuyPercentage;
    }

    /**
     * @dev Returns the maximum sell transaction amount
     * @return uint256 Maximum sell transaction amount
     */
    function getMaxSellTxAmount() external view returns (uint256) {
        return s_sellMaxTxAmount;
    }

    /**
     * @dev Returns the maximum buy transaction amount
     * @return uint256 Maximum buy transaction amount
     */
    function getMaxBuyTxAmount() external view returns (uint256) {
        return s_buyMaxTxAmount;
    }

    /**
     * @dev Overrides ERC20 transfer with additional functionality
     * @param to Recipient address
     * @param value Amount to transfer
     * @return bool True if transfer succeeds
     * @notice Applies sell tax if recipient is a valid trading pair
     * @notice Enforces transaction delay and max holding limits
     */
    function transfer(address to, uint256 value) 
        public override
        checkTransactionDelay
        checkMaxHolding(to, value)
        checkMaxTransactions(msg.sender, to, value)
        checkBlacklisted(msg.sender)
        checkBlacklisted(to)
        returns (bool) 
    {
        uint256 netAmount = _beforeTokenTransfer(msg.sender, to, value);
        _transfer(msg.sender, to, netAmount);
        return true;
    }

    /**
     * @dev Overrides ERC20 transferFrom with additional functionality
     * @param from Sender address
     * @param to Recipient address
     * @param value Amount to transfer
     * @return bool True if transfer succeeds
     * @notice Applies sell tax if recipient is a valid trading pair
     * @notice Enforces transaction delay and max holding limits
     */
    function transferFrom(address from, address to, uint256 value) 
        public override
        checkTransactionDelay
        checkMaxHolding(to, value)
        checkMaxTransactions(from, to, value)
        checkBlacklisted(from)
        checkBlacklisted(to)
        returns (bool) 
    {
        _spendAllowance(from, msg.sender, value);
        uint256 netAmount = _beforeTokenTransfer(from, to, value);
        _transfer(from, to, netAmount);
        return true;
    }

    function _beforeTokenTransfer(address from, address to, uint256 value) 
        internal returns (uint256 netAmount)
    {
        netAmount = value;
        // If trading is disabled, only allow owner and whitelisted addresses to transfer
        if (!s_tradingEnabled) {
            bool isTradingEnabledExempt = from == owner() || 
                        to == owner() ||
                        whitelists[from] ||
                        whitelists[to] ||
                        from == address(this) ||
                        to == address(this) ||
                        from == s_buyTaxAddress ||
                        to == s_buyTaxAddress;
            if (!isTradingEnabledExempt) {
                revert ZubaTheSuperDog__TradingDisabled();
            }
        }

        if(s_lpPairs[to]) {
                bool isExempt = from == address(this) || 
                            from == owner() || 
                            s_lpPairs[from] ||
                            whitelists[from] || 
                            from == s_buyTaxAddress;

                if (!isExempt) {
                    uint256 taxAmount = (value * s_sellTaxPercentage) / 1000;

                    // Check for truncation to zero and adjust
                    if (taxAmount == 0 && value > 0) {
                        taxAmount = 1; // Minimum tax of 1e-18 tokens
                    }

                    netAmount -= taxAmount;
                    super._transfer(from, s_sellTaxLpAddress, taxAmount);
                }
        } else if (s_lpPairs[from]) {
            bool isExempt = to == address(this) || 
                        to == owner() || 
                        s_lpPairs[to] ||
                        whitelists[to] || 
                        to == s_buyTaxAddress;
            if (!isExempt) {
                uint256 taxAmount = (value * s_buyTaxPercentage) / 1000;

                // Check for truncation to zero and adjust
                if (taxAmount == 0 && value > 0) {
                    taxAmount = 1; // Minimum tax of 1e-18 tokens
                }

                netAmount -= taxAmount;
                super._transfer(from, s_buyTaxAddress, taxAmount);
            }
        }
    }
     /**
     * @dev Updates balances and enforces the token cap
     * @param from Sender address
     * @param to Recipient address
     * @param value Amount being transferred
     */
    function _update(address from, address to, uint256 value)
        internal
        override(ERC20, ERC20Capped)
    {
        // When minting (from == address(0)), check cap
        if (from == address(0)) {
            if (totalSupply() + value > MAX_SUPPLY) revert ZubaTheSuperDog__ExceedMaxSupply();
        }
        super._update(from, to, value);
    }
}