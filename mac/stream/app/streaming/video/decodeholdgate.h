#pragma once

#include <atomic>

class DecodeHoldGate
{
public:
    enum class Action
    {
        Decode,
        Skip,
        NeedKeyFrame
    };

    void reset()
    {
        m_State.store(State::Decoding, std::memory_order_release);
    }

    void setHold(bool hold)
    {
        if (hold) {
            m_State.store(State::Holding, std::memory_order_release);
            return;
        }

        State expected = State::Holding;
        m_State.compare_exchange_strong(expected, State::NeedKeyFrame,
                                        std::memory_order_acq_rel,
                                        std::memory_order_acquire);
    }

    bool isHolding() const
    {
        return m_State.load(std::memory_order_acquire) == State::Holding;
    }

    bool shouldDiscardDecodedFrame() const
    {
        return m_State.load(std::memory_order_acquire) != State::Decoding;
    }

    Action action(bool isKeyFrame)
    {
        for (;;) {
            const State state = m_State.load(std::memory_order_acquire);
            if (state == State::Holding) {
                return Action::Skip;
            }
            if (state == State::Decoding) {
                return Action::Decode;
            }
            if (!isKeyFrame) {
                return Action::NeedKeyFrame;
            }

            State expected = State::NeedKeyFrame;
            if (m_State.compare_exchange_strong(expected, State::Decoding,
                                                std::memory_order_acq_rel,
                                                std::memory_order_acquire)) {
                return Action::Decode;
            }
        }
    }

private:
    enum class State
    {
        Decoding,
        Holding,
        NeedKeyFrame
    };

    std::atomic<State> m_State{State::Decoding};
};