import { describe, it, expect, beforeEach } from 'vitest'

// Mock Clarinet contract interaction
interface ContractCall {
  function: string
  args: any[]
  sender: string
}

interface ContractResponse {
  result: string
  success: boolean
  value?: any
}

// Mock contract state
class MockPaymentGateway {
  private paymentCounter = 0
  private payments = new Map()
  private merchantBalances = new Map()
  private treasuryBalance = 0
  private authorizedOracles = new Set(['SP2J6ZY48GV1EZ5V2V5RB9MP66SW86PYKKNRV9EJ7'])
  
  createPaymentRequest(amount: number, networkId: number, externalAddress: string, expiryHours: number, sender: string): ContractResponse {
    if (amount <= 0) {
      return { result: 'err u104', success: false } // ERR_INVALID_AMOUNT
    }
    
    if (![1, 2, 3, 4].includes(networkId)) {
      return { result: 'err u105', success: false } // ERR_INVALID_NETWORK
    }
    
    this.paymentCounter++
    const feeAmount = Math.floor(amount * 0.025) // 2.5% fee
    const currentTime = Date.now()
    
    this.payments.set(this.paymentCounter, {
      merchant: sender,
      amountRequested: amount,
      networkId,
      externalAddress,
      status: 'pending',
      createdAt: currentTime,
      expiryTime: currentTime + (expiryHours * 3600000),
      feeAmount,
      settledAmount: 0
    })
    
    return { result: `ok u${this.paymentCounter}`, success: true, value: this.paymentCounter }
  }
  
  confirmPayment(paymentId: number, txHash: string, confirmedAmount: number, sender: string): ContractResponse {
    if (!this.authorizedOracles.has(sender)) {
      return { result: 'err u106', success: false } // ERR_ORACLE_NOT_AUTHORIZED
    }
    
    const payment = this.payments.get(paymentId)
    if (!payment) {
      return { result: 'err u101', success: false } // ERR_PAYMENT_NOT_FOUND
    }
    
    if (payment.status !== 'pending') {
      return { result: 'err u102', success: false } // ERR_PAYMENT_ALREADY_SETTLED
    }
    
    if (Date.now() > payment.expiryTime) {
      return { result: 'err u103', success: false } // ERR_PAYMENT_EXPIRED
    }
    
    payment.status = 'confirmed'
    payment.externalTxHash = txHash
    
    return { result: 'ok true', success: true }
  }
  
  settlePayment(paymentId: number, sender: string): ContractResponse {
    if (!this.authorizedOracles.has(sender)) {
      return { result: 'err u106', success: false }
    }
    
    const payment = this.payments.get(paymentId)
    if (!payment) {
      return { result: 'err u101', success: false }
    }
    
    if (payment.status !== 'confirmed') {
      return { result: 'err u101', success: false }
    }
    
    const netAmount = payment.amountRequested - payment.feeAmount
    
    // Update merchant balance
    const currentBalance = this.merchantBalances.get(payment.merchant) || 0
    this.merchantBalances.set(payment.merchant, currentBalance + netAmount)
    
    // Update treasury
    this.treasuryBalance += payment.feeAmount
    
    // Update payment
    payment.status = 'settled'
    payment.settledAmount = netAmount
    
    return { result: `ok u${netAmount}`, success: true, value: netAmount }
  }
  
  getMerchantBalance(merchant: string): number {
    return this.merchantBalances.get(merchant) || 0
  }
  
  getTreasuryBalance(): number {
    return this.treasuryBalance
  }
  
  getPaymentRequest(paymentId: number) {
    return this.payments.get(paymentId)
  }
  
  withdrawMerchantBalance(amount: number, sender: string): ContractResponse {
    const currentBalance = this.getMerchantBalance(sender)
    
    if (amount > currentBalance) {
      return { result: 'err u107', success: false } // ERR_INSUFFICIENT_BALANCE
    }
    
    if (amount <= 0) {
      return { result: 'err u104', success: false } // ERR_INVALID_AMOUNT
    }
    
    this.merchantBalances.set(sender, currentBalance - amount)
    return { result: `ok u${amount}`, success: true, value: amount }
  }
}

describe('Multi-chain Payment Gateway', () => {
  let contract: MockPaymentGateway
  const merchant = 'SP1HTBVD3JG9C05J7HBJTHGR0GGW7KXW28M5JS8QE'
  const oracle = 'SP2J6ZY48GV1EZ5V2V5RB9MP66SW86PYKKNRV9EJ7'
  const unauthorizedUser = 'SP3FBR2AGK5H9QBDH3EEN6DF8EK8JY7RX8QJ5SVTE'

  beforeEach(() => {
    contract = new MockPaymentGateway()
  })

  describe('Payment Request Creation', () => {
    it('should create a payment request successfully', () => {
      const response = contract.createPaymentRequest(
        1000000, // 1 STX in microSTX
        1, // Bitcoin network
        'bc1qxy2kgdygjrsqtzq2n0yrf2493p83kkfjhx0wlh',
        24, // 24 hours expiry
        merchant
      )
      
      expect(response.success).toBe(true)
      expect(response.value).toBe(1)
      
      const payment = contract.getPaymentRequest(1)
      expect(payment).toBeDefined()
      expect(payment.merchant).toBe(merchant)
      expect(payment.amountRequested).toBe(1000000)
      expect(payment.status).toBe('pending')
      expect(payment.feeAmount).toBe(25000) // 2.5% of 1000000
    })

    it('should reject invalid payment amounts', () => {
      const response = contract.createPaymentRequest(0, 1, 'address', 24, merchant)
      expect(response.success).toBe(false)
      expect(response.result).toBe('err u104') // ERR_INVALID_AMOUNT
    })

    it('should reject unsupported networks', () => {
      const response = contract.createPaymentRequest(1000000, 99, 'address', 24, merchant)
      expect(response.success).toBe(false)
      expect(response.result).toBe('err u105') // ERR_INVALID_NETWORK
    })
  })

  describe('Payment Confirmation', () => {
    it('should confirm payment by authorized oracle', () => {
      // Create payment request first
      const createResponse = contract.createPaymentRequest(1000000, 1, 'btc-address', 24, merchant)
      expect(createResponse.success).toBe(true)
      
      const paymentId = createResponse.value!
      
      // Confirm payment
      const confirmResponse = contract.confirmPayment(
        paymentId,
        '0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef12',
        1000000,
        oracle
      )
      
      expect(confirmResponse.success).toBe(true)
      
      const payment = contract.getPaymentRequest(paymentId)
      expect(payment.status).toBe('confirmed')
      expect(payment.externalTxHash).toBeDefined()
    })

    it('should reject confirmation from unauthorized oracle', () => {
      const createResponse = contract.createPaymentRequest(1000000, 1, 'btc-address', 24, merchant)
      const paymentId = createResponse.value!
      
      const confirmResponse = contract.confirmPayment(
        paymentId,
        'tx-hash',
        1000000,
        unauthorizedUser
      )
      
      expect(confirmResponse.success).toBe(false)
      expect(confirmResponse.result).toBe('err u106') // ERR_ORACLE_NOT_AUTHORIZED
    })

    it('should reject confirmation of non-existent payment', () => {
      const confirmResponse = contract.confirmPayment(999, 'tx-hash', 1000000, oracle)
      expect(confirmResponse.success).toBe(false)
      expect(confirmResponse.result).toBe('err u101') // ERR_PAYMENT_NOT_FOUND
    })
  })

  describe('Payment Settlement', () => {
    it('should settle confirmed payment successfully', () => {
      // Create and confirm payment
      const createResponse = contract.createPaymentRequest(1000000, 1, 'btc-address', 24, merchant)
      const paymentId = createResponse.value!
      
      contract.confirmPayment(paymentId, 'tx-hash', 1000000, oracle)
      
      // Settle payment
      const settleResponse = contract.settlePayment(paymentId, oracle)
      expect(settleResponse.success).toBe(true)
      
      const expectedNetAmount = 1000000 - 25000 // Amount minus 2.5% fee
      expect(settleResponse.value).toBe(expectedNetAmount)
      
      // Check balances
      expect(contract.getMerchantBalance(merchant)).toBe(expectedNetAmount)
      expect(contract.getTreasuryBalance()).toBe(25000)
      
      const payment = contract.getPaymentRequest(paymentId)
      expect(payment.status).toBe('settled')
      expect(payment.settledAmount).toBe(expectedNetAmount)
    })

    it('should reject settlement of unconfirmed payment', () => {
      const createResponse = contract.createPaymentRequest(1000000, 1, 'btc-address', 24, merchant)
      const paymentId = createResponse.value!
      
      const settleResponse = contract.settlePayment(paymentId, oracle)
      expect(settleResponse.success).toBe(false)
      expect(settleResponse.result).toBe('err u101') // ERR_PAYMENT_NOT_FOUND
    })
  })

  describe('Merchant Withdrawal', () => {
    it('should allow merchant to withdraw settled balance', () => {
      // Setup: Create, confirm, and settle a payment
      const createResponse = contract.createPaymentRequest(1000000, 1, 'btc-address', 24, merchant)
      const paymentId = createResponse.value!
      
      contract.confirmPayment(paymentId, 'tx-hash', 1000000, oracle)
      contract.settlePayment(paymentId, oracle)
      
      const expectedNetAmount = 975000 // 1000000 - 25000 fee
      expect(contract.getMerchantBalance(merchant)).toBe(expectedNetAmount)
      
      // Withdraw partial amount
      const withdrawAmount = 500000
      const withdrawResponse = contract.withdrawMerchantBalance(withdrawAmount, merchant)
      
      expect(withdrawResponse.success).toBe(true)
      expect(withdrawResponse.value).toBe(withdrawAmount)
      expect(contract.getMerchantBalance(merchant)).toBe(expectedNetAmount - withdrawAmount)
    })

    it('should reject withdrawal of insufficient balance', () => {
      const withdrawResponse = contract.withdrawMerchantBalance(1000000, merchant)
      expect(withdrawResponse.success).toBe(false)
      expect(withdrawResponse.result).toBe('err u107') // ERR_INSUFFICIENT_BALANCE
    })

    it('should reject zero amount withdrawal', () => {
      const withdrawResponse = contract.withdrawMerchantBalance(0, merchant)
      expect(withdrawResponse.success).toBe(false)
      expect(withdrawResponse.result).toBe('err u104') // ERR_INVALID_AMOUNT
    })
  })

  describe('Multiple Network Support', () => {
    it('should handle payments from different networks', () => {
      const networks = [
        { id: 1, name: 'Bitcoin', address: 'bc1qxy2kgdygjrsqtzq2n0yrf2493p83kkfjhx0wlh' },
        { id: 2, name: 'Ethereum', address: '0x742d35Cc6634C0532925a3b8D0' },
        { id: 3, name: 'Polygon', address: '0x742d35Cc6634C0532925a3b8D0' },
        { id: 4, name: 'BSC', address: '0x742d35Cc6634C0532925a3b8D0' }
      ]
      
      networks.forEach((network, index) => {
        const response = contract.createPaymentRequest(
          1000000,
          network.id,
          network.address,
          24,
          merchant
        )
        
        expect(response.success).toBe(true)
        expect(response.value).toBe(index + 1)
        
        const payment = contract.getPaymentRequest(index + 1)
        expect(payment.networkId).toBe(network.id)
        expect(payment.externalAddress).toBe(network.address)
      })
    })
  })

  describe('Fee Calculation', () => {
    it('should calculate fees correctly for different amounts', () => {
      const testCases = [
        { amount: 1000000, expectedFee: 25000 }, // 1 STX -> 0.025 STX fee
        { amount: 2000000, expectedFee: 50000 }, // 2 STX -> 0.05 STX fee
        { amount: 100000, expectedFee: 2500 },   // 0.1 STX -> 0.0025 STX fee
      ]
      
      testCases.forEach((testCase, index) => {
        const response = contract.createPaymentRequest(
          testCase.amount,
          1,
          'btc-address',
          24,
          merchant
        )
        
        expect(response.success).toBe(true)
        
        const payment = contract.getPaymentRequest(response.value!)
        expect(payment.feeAmount).toBe(testCase.expectedFee)
      })
    })
  })
})