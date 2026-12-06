package com.vanmors.abds.service;

import com.vanmors.abds.exception.NotFoundException;
import com.vanmors.abds.model.PaymentList;
import com.vanmors.abds.repository.PaymentRepository;
import com.vanmors.abds.repository.RealtyRepository;

public class PaymentService {

    private final PaymentRepository paymentRepository;
    private final RealtyRepository realtyRepository;

    public PaymentService(final PaymentRepository paymentRepository, final RealtyRepository realtyRepository) {
        this.paymentRepository = paymentRepository;
        this.realtyRepository = realtyRepository;
    }

    public PaymentList getPage(final long realtyId, final long limit, final long offset) {
        if (realtyRepository.findById(realtyId).isEmpty()) {
            throw new NotFoundException();
        }
        return new PaymentList(
                paymentRepository.findPage(realtyId, limit, offset),
                paymentRepository.countByRealty(realtyId));
    }
}
